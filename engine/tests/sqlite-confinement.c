#define _GNU_SOURCE 1
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>
#include <sqlite3.h>

#define AJO_RESOLVE_NO_MAGICLINKS 0x02
#define AJO_RESOLVE_BENEATH 0x08

typedef struct { uint64_t flags, mode, resolve; } AjoOpenHow;

static char root[PATH_MAX], database_path[PATH_MAX], backup_path[PATH_MAX];
static char attach_path[PATH_MAX], vacuum_path[PATH_MAX];

static void remove_sqlite_files(const char *path) {
	char sidecar[PATH_MAX];
	unlink(path);
	if (snprintf(sidecar, sizeof(sidecar), "%s-wal", path) > 0) { unlink(sidecar); }
	if (snprintf(sidecar, sizeof(sidecar), "%s-shm", path) > 0) { unlink(sidecar); }
	if (snprintf(sidecar, sizeof(sidecar), "%s-journal", path) > 0) { unlink(sidecar); }
}

static void cleanup(void) {
	remove_sqlite_files(database_path); remove_sqlite_files(backup_path);
	remove_sqlite_files(attach_path); remove_sqlite_files(vacuum_path);
	if (root[0]) { rmdir(root); }
}

static int fail(const char *operation, sqlite3 *database, int code) {
	const char *message = database ? sqlite3_errmsg(database) : sqlite3_errstr(code);
	fprintf(stderr, "[ajo] [error] SQLite confinement probe %s: %s (%d)\n",
		operation, message, code);
	return -1;
}

static int authorize(void *opaque, int action, const char *first,
	const char *second, const char *database, const char *trigger) {
	(void)opaque; (void)database; (void)trigger;
	if (action == SQLITE_ATTACH && (!first || *first)) { return SQLITE_DENY; }
	if (action == SQLITE_PRAGMA && first && ((second && !strcasecmp(first, "temp_store")) ||
		!strcasecmp(first, "temp_store_directory") ||
		!strcasecmp(first, "data_store_directory"))) { return SQLITE_DENY; }
	if (action == SQLITE_FUNCTION && second && !strcasecmp(second, "load_extension")) {
		return SQLITE_DENY;
	}
	return SQLITE_OK;
}

static int confined_parent(const char *path, const char **base) {
	const char *slash; char relative[PATH_MAX]; size_t root_length, parent_length;
	AjoOpenHow how = {
		.flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC,
		.resolve = AJO_RESOLVE_BENEATH | AJO_RESOLVE_NO_MAGICLINKS,
	};
	int root_fd, directory, saved;
	root_length = strlen(root); slash = strrchr(path, '/');
	if (!slash || !slash[1] || strncmp(path, root, root_length) ||
		(path[root_length] != '/' && path[root_length] != 0)) {
		errno = EXDEV; return -1;
	}
	parent_length = (size_t)(slash - path);
	if (parent_length == root_length) { strcpy(relative, "."); }
	else {
		parent_length -= root_length + 1;
		if (parent_length + 1 > sizeof(relative)) { errno = ENAMETOOLONG; return -1; }
		memcpy(relative, path + root_length + 1, parent_length); relative[parent_length] = 0;
	}
	root_fd = open(root, O_PATH | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
	if (root_fd < 0) { return -1; }
	directory = (int)syscall(SYS_openat2, root_fd, relative, &how, sizeof(how));
	saved = errno; close(root_fd); errno = saved;
	if (directory >= 0) { *base = slash + 1; }
	return directory;
}

static int memory_row(void *opaque, int count, char **values, char **names) {
	(void)names; if (count != 1 || !values[0] || strcmp(values[0], "2")) { return 1; }
	*(int *)opaque = 1; return 0;
}

static int confined_open(const char *path, int flags, sqlite3 **database) {
	const char *base; int directory = -1, code, memory = 0;
	if (strcmp(path, ":memory:")) {
		directory = confined_parent(path, &base);
		if (directory < 0) {
			fprintf(stderr, "[ajo] [error] SQLite confinement probe cannot validate %s: %s\n",
				path, strerror(errno));
			return -1;
		}
		(void)base;
	}
	code = sqlite3_open_v2(path, database, flags | SQLITE_OPEN_NOFOLLOW, NULL);
	if (directory >= 0) { close(directory); }
	if (code != SQLITE_OK) { fail("open", *database, code); return -1; }
	code = sqlite3_exec(*database, "PRAGMA temp_store=MEMORY; PRAGMA temp_store",
		memory_row, &memory, NULL);
	if (code == SQLITE_OK && !memory) { code = SQLITE_ERROR; }
	if (code != SQLITE_OK) { fail("confine temp storage", *database, code); return -1; }
	code = sqlite3_set_authorizer(*database, authorize, NULL);
	if (code != SQLITE_OK) { fail("install authorizer", *database, code); return -1; }
	return 0;
}

/* No descriptor may point at a SQLite temp spill file: with temp_store forced
   to memory, an etilqs_* target means confinement failed. */
static int no_disk_temp(void) {
	DIR *directory = opendir("/proc/self/fd"); struct dirent *entry;
	char link[64], target[PATH_MAX]; ssize_t length; int clean = 1;
	if (!directory) { return -1; }
	while ((entry = readdir(directory))) {
		if (entry->d_name[0] == '.') { continue; }
		if (snprintf(link, sizeof(link), "/proc/self/fd/%s", entry->d_name) < 0) { continue; }
		length = readlink(link, target, sizeof(target) - 1);
		if (length < 0) { continue; }
		target[length] = 0;
		if (strstr(target, "etilqs")) { clean = 0; }
	}
	closedir(directory);
	if (!clean) {
		fprintf(stderr, "[ajo] [error] SQLite confinement probe found a disk temp file\n");
	}
	return clean ? 0 : -1;
}

static int execute(sqlite3 *database, const char *sql, const char *operation) {
	char *message = NULL; int code = sqlite3_exec(database, sql, NULL, NULL, &message);
	if (code == SQLITE_OK) { return 0; }
	fprintf(stderr, "[ajo] [error] SQLite confinement probe %s: %s (%d)\n",
		operation, message ? message : sqlite3_errmsg(database), code);
	sqlite3_free(message); return -1;
}

static int scalar_integer(sqlite3 *database, const char *sql, int *value) {
	sqlite3_stmt *statement = NULL; int code = sqlite3_prepare_v2(database, sql, -1, &statement, NULL);
	if (code != SQLITE_OK) { return fail(sql, database, code); }
	code = sqlite3_step(statement);
	if (code != SQLITE_ROW || sqlite3_column_type(statement, 0) != SQLITE_INTEGER) {
		sqlite3_finalize(statement); return fail(sql, database, code);
	}
	*value = sqlite3_column_int(statement, 0); code = sqlite3_finalize(statement);
	return code == SQLITE_OK ? 0 : fail(sql, database, code);
}

static int scalar_text(sqlite3 *database, const char *sql, const char *expected) {
	sqlite3_stmt *statement = NULL; const unsigned char *value;
	int code = sqlite3_prepare_v2(database, sql, -1, &statement, NULL), equal;
	if (code != SQLITE_OK) { return fail(sql, database, code); }
	code = sqlite3_step(statement); value = code == SQLITE_ROW ? sqlite3_column_text(statement, 0) : NULL;
	equal = value && !strcmp((const char *)value, expected);
	if (sqlite3_finalize(statement) != SQLITE_OK || !equal) {
		fprintf(stderr, "[ajo] [error] SQLite confinement probe %s returned an unexpected value\n", sql);
		return -1;
	}
	return 0;
}

static int reserve_backup(void) {
	const char *base; int directory, fd, saved;
	directory = confined_parent(backup_path, &base);
	if (directory < 0) { return -1; }
	fd = openat(directory, base,
		O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
	saved = errno; close(directory); errno = saved;
	if (fd < 0) { return -1; }
	return close(fd);
}

static int backup_database(sqlite3 *source) {
	sqlite3 *destination = NULL; sqlite3_backup *backup = NULL; int code, finish;
	if (reserve_backup() < 0) {
		fprintf(stderr, "[ajo] [error] SQLite confinement probe cannot reserve backup: %s\n",
			strerror(errno));
		return -1;
	}
	if (confined_open(backup_path, SQLITE_OPEN_READWRITE, &destination) < 0) {
		if (destination) { sqlite3_close_v2(destination); }
		return -1;
	}
	backup = sqlite3_backup_init(destination, "main", source, "main");
	if (!backup) { code = sqlite3_errcode(destination); goto failed; }
	do { code = sqlite3_backup_step(backup, 128); } while (code == SQLITE_OK);
	finish = sqlite3_backup_finish(backup); backup = NULL;
	if (code == SQLITE_DONE) { code = finish; }
	if (code != SQLITE_OK) { goto failed; }
	code = sqlite3_close(destination);
	if (code != SQLITE_OK) {
		fail("close backup", destination, code); sqlite3_close_v2(destination); return -1;
	}
	destination = NULL;
	return 0;
failed:
	if (backup) { sqlite3_backup_finish(backup); }
	fail("backup", destination, code);
	if (destination) { sqlite3_close_v2(destination); }
	return -1;
}

static int denied(sqlite3 *database, char *sql, const char *path,
	const char *operation) {
	char *message = NULL; int code = sqlite3_exec(database, sql, NULL, NULL, &message);
	sqlite3_free(sql); sqlite3_free(message);
	if (code != SQLITE_AUTH || (path && access(path, F_OK) == 0)) {
		fprintf(stderr, "[ajo] [error] SQLite confinement probe %s was not denied (%d)\n",
			operation, code);
		return -1;
	}
	return 0;
}

int main(void) {
	sqlite3 *database = NULL, *memory = NULL, *copy = NULL;
	char template[] = "/tmp/ajo-sqlite-probe.XXXXXX";
	char journal[PATH_MAX], shared[PATH_MAX], wal[PATH_MAX];
	char *sql; struct stat info; int value, schema, version, code;
	if (sqlite3_libversion_number() < 3053000 || sqlite3_libversion_number() >= 3054000) {
		fprintf(stderr, "[ajo] [error] SQLite confinement probe requires SQLite 3.53.x, found %s\n",
			sqlite3_libversion());
		return 1;
	}
	if (!mkdtemp(template) || snprintf(root, sizeof(root), "%s", template) < 0 ||
		snprintf(database_path, sizeof(database_path), "%s/database.db", root) < 0 ||
		snprintf(backup_path, sizeof(backup_path), "%s/backup.db", root) < 0 ||
		snprintf(attach_path, sizeof(attach_path), "%s/attached.db", root) < 0 ||
		snprintf(vacuum_path, sizeof(vacuum_path), "%s/vacuum.db", root) < 0) {
		fprintf(stderr, "[ajo] [error] SQLite confinement probe cannot create paths\n");
		return 1;
	}
	atexit(cleanup);
	printf("sqlite-version %s\n", sqlite3_libversion());
	if (confined_open(database_path,
		SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, &database) < 0 ||
		execute(database,
			"PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000; "
			"PRAGMA synchronous=NORMAL; CREATE TABLE item(id INTEGER PRIMARY KEY, value TEXT); "
			"CREATE INDEX item_value ON item(value); BEGIN; "
			"INSERT INTO item VALUES(1, 'before'); INSERT INTO item VALUES(2, 'delete'); "
			"SAVEPOINT nested; UPDATE item SET value='temporary' WHERE id=1; "
			"ROLLBACK TO nested; UPDATE item SET value='after' WHERE id=1; RELEASE nested; "
			"DELETE FROM item WHERE id=2; COMMIT",
			"admin SQL") < 0 || stat(database_path, &info) < 0 || !S_ISREG(info.st_mode)) {
		goto failed;
	}
	puts("create-new PASS");
	if (scalar_integer(database, "PRAGMA foreign_keys", &value) < 0 || value != 1 ||
		scalar_text(database, "PRAGMA journal_mode", "wal") < 0 ||
		scalar_integer(database, "PRAGMA busy_timeout", &value) < 0 || value != 5000 ||
		scalar_integer(database, "PRAGMA synchronous", &value) < 0 || value != 1 ||
		scalar_text(database, "SELECT value FROM item WHERE id=1", "after") < 0) {
		goto failed;
	}
	puts("admin-authorizer PASS");
	if (snprintf(wal, sizeof(wal), "%s-wal", database_path) < 0 ||
		snprintf(shared, sizeof(shared), "%s-shm", database_path) < 0 ||
		access(wal, F_OK) < 0 || access(shared, F_OK) < 0 ||
		execute(database, "PRAGMA wal_checkpoint(TRUNCATE)", "WAL checkpoint") < 0) {
		goto failed;
	}
	puts("wal-checkpoint PASS");
	if (execute(database, "PRAGMA journal_mode=DELETE; BEGIN IMMEDIATE; "
		"INSERT INTO item VALUES(3, 'journal')", "rollback journal write") < 0 ||
		snprintf(journal, sizeof(journal), "%s-journal", database_path) < 0 ||
		access(journal, F_OK) < 0 || execute(database, "ROLLBACK", "rollback") < 0) {
		goto failed;
	}
	puts("journal PASS");
	code = sqlite3_close(database);
	if (code != SQLITE_OK) { goto failed; }
	database = NULL;
	if (confined_open(database_path, SQLITE_OPEN_READWRITE, &database) < 0 ||
		scalar_text(database, "SELECT value FROM item WHERE id=1", "after") < 0) {
		goto failed;
	}
	puts("reopen PASS");
	if (scalar_integer(database, "PRAGMA schema_version", &schema) < 0 || schema <= 0 ||
		scalar_integer(database, "PRAGMA data_version", &version) < 0 || version <= 0 ||
		backup_database(database) < 0) {
		goto failed;
	}
	puts("backup-coordinator PASS");
	if (confined_open(backup_path, SQLITE_OPEN_READONLY, &copy) < 0 ||
		scalar_text(copy, "SELECT value FROM item WHERE id=1", "after") < 0) {
		goto failed;
	}
	code = sqlite3_close(copy);
	if (code != SQLITE_OK) { goto failed; }
	copy = NULL; puts("backup PASS");
	if (confined_open(":memory:", SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, &memory) < 0 ||
		execute(memory, "CREATE TABLE memory(value INTEGER); INSERT INTO memory VALUES(1)",
			"memory database") < 0 ||
		scalar_integer(memory, "SELECT value FROM memory", &value) < 0 || value != 1) {
		goto failed;
	}
	puts("memory PASS");
	if (scalar_integer(database, "PRAGMA temp_store", &value) < 0 || value != 2 ||
		denied(database, sqlite3_mprintf("PRAGMA temp_store=FILE"), NULL,
			"temp_store change") < 0 ||
		scalar_integer(database, "PRAGMA temp_store", &value) < 0 || value != 2) {
		goto failed;
	}
	puts("temp-store PASS");
	if (execute(database,
		"CREATE TEMP TABLE spill AS WITH RECURSIVE n(i) AS "
		"(SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i < 20000) "
		"SELECT i AS id, randomblob(200) AS value FROM n; "
		"CREATE INDEX temp.spill_value ON spill(value)", "temp spill") < 0 ||
		scalar_integer(database,
			"SELECT count(*) FROM (SELECT DISTINCT value FROM spill)", &value) < 0 ||
		value != 20000 || no_disk_temp() < 0 ||
		execute(database, "DROP TABLE temp.spill", "temp spill cleanup") < 0) {
		goto failed;
	}
	puts("temp-spill-memory PASS");
	if (execute(database, "VACUUM", "plain VACUUM") < 0 || no_disk_temp() < 0) {
		goto failed;
	}
	puts("vacuum PASS");
	if (execute(database,
		"ATTACH DATABASE '' AS scratch; CREATE TABLE scratch.item(value INTEGER); "
		"INSERT INTO scratch.item VALUES(1)", "empty attach") < 0 ||
		scalar_integer(database, "SELECT value FROM scratch.item", &value) < 0 ||
		value != 1 || no_disk_temp() < 0 ||
		execute(database, "DETACH scratch", "empty detach") < 0) {
		goto failed;
	}
	puts("attach-empty PASS");
	sql = sqlite3_mprintf("ATTACH DATABASE %Q AS attached", attach_path);
	if (!sql || denied(database, sql, attach_path, "ATTACH") < 0) { goto failed; }
	puts("attach-denied PASS");
	sql = sqlite3_mprintf("VACUUM INTO %Q", vacuum_path);
	if (!sql || denied(database, sql, vacuum_path, "VACUUM INTO") < 0) { goto failed; }
	puts("vacuum-into-denied PASS");
	code = sqlite3_close(memory);
	if (code != SQLITE_OK) { goto failed; }
	memory = NULL; code = sqlite3_close(database);
	if (code != SQLITE_OK) { goto failed; }
	database = NULL;
	return 0;
failed:
	if (copy) { sqlite3_close_v2(copy); }
	if (memory) { sqlite3_close_v2(memory); }
	if (database) { sqlite3_close_v2(database); }
	return 1;
}
