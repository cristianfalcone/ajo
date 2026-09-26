#define _GNU_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "modules.h"
#include "sha256.h"

#define AJO_PAGES_SQLITE_HEADER 100
#define AJO_PAGES_PARENT_HASH 32
#define AJO_PAGES_HEADER_BYTES (36 + AJO_PAGES_PARENT_HASH)
#define AJO_PAGES_SQLITE_LIMIT 0xfffffffeULL

/* v3 embeds the complete parent's SHA-256 after the 36-byte shape prefix. */
static const uint8_t ajo_pages_magic[8] = {'A', 'J', 'O', 'D', 'L', 'T', '3', 0};
static const uint8_t ajo_pages_sqlite[16] = "SQLite format 3";

typedef struct {
	int fd, directory, created;
	const char *base;
} AjoPagesOutput;

typedef struct {
	struct stat metadata;
	uint32_t page_size;
	uint64_t page_count;
} AjoPagesDatabase;

static uint32_t ajo_pages_be32(const uint8_t *bytes) {
	return ((uint32_t)bytes[0] << 24) | ((uint32_t)bytes[1] << 16) |
		((uint32_t)bytes[2] << 8) | bytes[3];
}

static uint64_t ajo_pages_be64(const uint8_t *bytes) {
	uint64_t value = 0; int index;
	for (index = 0; index < 8; index++) { value = (value << 8) | bytes[index]; }
	return value;
}

static void ajo_pages_put32(uint8_t *bytes, uint32_t value) {
	bytes[0] = (uint8_t)(value >> 24); bytes[1] = (uint8_t)(value >> 16);
	bytes[2] = (uint8_t)(value >> 8); bytes[3] = (uint8_t)value;
}

static void ajo_pages_put64(uint8_t *bytes, uint64_t value) {
	int index;
	for (index = 7; index >= 0; index--) { bytes[index] = (uint8_t)value; value >>= 8; }
}

static int ajo_pages_read(JSContext *ctx, int fd, void *buffer, size_t length,
	off_t offset, const char *name) {
	uint8_t *bytes = buffer; size_t done = 0;
	while (done < length) {
		ssize_t count = pread(fd, bytes + done, length - done, offset + (off_t)done);
		if (count < 0 && errno == EINTR) { continue; }
		if (count < 0) { JS_ThrowInternalError(ctx, "cannot read %s: %s", name, strerror(errno)); return -1; }
		if (!count) { JS_ThrowTypeError(ctx, "%s ended before its declared length", name); return -1; }
		done += (size_t)count;
	}
	return 0;
}

static int ajo_pages_write(JSContext *ctx, int fd, const void *buffer,
	size_t length, const char *name) {
	const uint8_t *bytes = buffer; size_t done = 0;
	while (done < length) {
		ssize_t count = write(fd, bytes + done, length - done);
		if (count < 0 && errno == EINTR) { continue; }
		if (count < 0) { JS_ThrowInternalError(ctx, "cannot write %s: %s", name, strerror(errno)); return -1; }
		if (!count) { JS_ThrowInternalError(ctx, "%s write made no progress", name); return -1; }
		done += (size_t)count;
	}
	return 0;
}

static int ajo_pages_pwrite(JSContext *ctx, int fd, const void *buffer,
	size_t length, off_t offset, const char *name) {
	const uint8_t *bytes = buffer; size_t done = 0;
	while (done < length) {
		ssize_t count = pwrite(fd, bytes + done, length - done, offset + (off_t)done);
		if (count < 0 && errno == EINTR) { continue; }
		if (count < 0) { JS_ThrowInternalError(ctx, "cannot write %s: %s", name, strerror(errno)); return -1; }
		if (!count) { JS_ThrowInternalError(ctx, "%s write made no progress", name); return -1; }
		done += (size_t)count;
	}
	return 0;
}

static int ajo_pages_database(JSContext *ctx, int fd, const char *name,
	AjoPagesDatabase *database) {
	uint8_t header[AJO_PAGES_SQLITE_HEADER];
	if (fstat(fd, &database->metadata) < 0) {
		JS_ThrowInternalError(ctx, "cannot inspect %s: %s", name, strerror(errno)); return -1;
	}
	if (!S_ISREG(database->metadata.st_mode) || database->metadata.st_size < (off_t)sizeof(header)) {
		JS_ThrowTypeError(ctx, "%s must be a regular SQLite database", name); return -1;
	}
	if (ajo_pages_read(ctx, fd, header, sizeof(header), 0, name) < 0) { return -1; }
	if (memcmp(header, ajo_pages_sqlite, sizeof(ajo_pages_sqlite))) {
		JS_ThrowTypeError(ctx, "%s has an invalid SQLite header", name); return -1;
	}
	/* Bytes 18/19 are the write/read file-format versions: 1 for a
	   rollback-journal image, 2 for WAL. A WAL main file may not hold the
	   latest committed pages, so diff/apply operate only on non-WAL images. */
	if (header[18] != 1 || header[19] != 1) {
		JS_ThrowTypeError(ctx, "%s must be a rollback-journal SQLite database, not WAL", name); return -1;
	}
	database->page_size = ((uint32_t)header[16] << 8) | header[17];
	if (database->page_size == 1) { database->page_size = 65536; }
	if (database->page_size < 512 || database->page_size > 65536 ||
		(database->page_size & (database->page_size - 1))) {
		JS_ThrowTypeError(ctx, "%s has an invalid SQLite page size", name); return -1;
	}
	if ((uint64_t)database->metadata.st_size % database->page_size) {
		JS_ThrowTypeError(ctx, "%s length is not a whole number of pages", name); return -1;
	}
	database->page_count = (uint64_t)database->metadata.st_size / database->page_size;
	if (!database->page_count || database->page_count > AJO_PAGES_SQLITE_LIMIT) {
		JS_ThrowRangeError(ctx, "%s page count is outside SQLite limits", name); return -1;
	}
	return 0;
}

static int ajo_pages_hash(JSContext *ctx, int fd,
	const AjoPagesDatabase *database, const char *name,
	uint8_t digest[AJO_PAGES_PARENT_HASH]) {
	AjoSha256 sha; uint8_t bytes[16384]; off_t offset = 0;
	ajo_sha256_init(&sha);
	while (offset < database->metadata.st_size) {
		off_t remaining = database->metadata.st_size - offset;
		size_t length = remaining > (off_t)sizeof(bytes) ? sizeof(bytes) : (size_t)remaining;
		if (ajo_pages_read(ctx, fd, bytes, length, offset, name) < 0) { return -1; }
		ajo_sha256_update(&sha, bytes, length); offset += (off_t)length;
	}
	ajo_sha256_final(&sha, digest); return 0;
}

static int ajo_pages_unchanged(JSContext *ctx, int fd,
	const AjoPagesDatabase *database, const char *name) {
	struct stat current;
	if (fstat(fd, &current) < 0) {
		JS_ThrowInternalError(ctx, "cannot re-inspect %s: %s", name, strerror(errno)); return -1;
	}
	if (current.st_dev != database->metadata.st_dev || current.st_ino != database->metadata.st_ino ||
		current.st_size != database->metadata.st_size ||
		current.st_mtim.tv_sec != database->metadata.st_mtim.tv_sec ||
		current.st_mtim.tv_nsec != database->metadata.st_mtim.tv_nsec ||
		current.st_ctim.tv_sec != database->metadata.st_ctim.tv_sec ||
		current.st_ctim.tv_nsec != database->metadata.st_ctim.tv_nsec) {
		JS_ThrowInternalError(ctx, "%s changed during page processing", name); return -1;
	}
	return 0;
}

static int ajo_pages_output_open(JSContext *ctx, const char *path,
	AjoPagesOutput *output) {
	memset(output, 0, sizeof(*output)); output->fd = -1; output->directory = -1;
	output->directory = ajo_fs_open_parent_authorized(ctx, path, &output->base);
	if (output->directory < 0) { return -1; }
	output->fd = openat(output->directory, output->base,
		O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
	if (output->fd < 0) {
		JS_ThrowInternalError(ctx, "cannot create page output: %s", strerror(errno)); return -1;
	}
	output->created = 1; return 0;
}

static int ajo_pages_output_finish(JSContext *ctx, AjoPagesOutput *output) {
	if (fsync(output->fd) < 0) {
		JS_ThrowInternalError(ctx, "cannot sync page output: %s", strerror(errno)); return -1;
	}
	if (close(output->fd) < 0) {
		output->fd = -1; JS_ThrowInternalError(ctx, "cannot close page output: %s", strerror(errno)); return -1;
	}
	output->fd = -1;
	if (fsync(output->directory) < 0) {
		JS_ThrowInternalError(ctx, "cannot sync page output directory: %s", strerror(errno)); return -1;
	}
	return 0;
}

static void ajo_pages_output_close(AjoPagesOutput *output, int keep) {
	if (output->fd >= 0) { close(output->fd); }
	if (output->created && !keep && output->directory >= 0) {
		unlinkat(output->directory, output->base, 0); fsync(output->directory);
	}
	if (output->directory >= 0) { close(output->directory); }
}

static int ajo_pages_close(JSContext *ctx, int *fd, const char *name) {
	int saved;
	if (close(*fd) < 0) {
		saved = errno; *fd = -1; JS_ThrowInternalError(ctx, "cannot close %s: %s", name, strerror(saved)); return -1;
	}
	*fd = -1; return 0;
}

static int ajo_pages_set(JSContext *ctx, JSValueConst object, const char *name,
	JSValue value) {
	return JS_DefinePropertyValueStr(ctx, object, name, value, JS_PROP_C_W_E);
} /* Consumes value. */

/* Borrows argv/data; owns copied paths, descriptors, and page buffers until return. */
JSValue ajo_diff_pages(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	char *old_path = NULL, *new_path = NULL, *delta_path = NULL;
	AjoPagesDatabase old_database, new_database; AjoPagesOutput output;
	uint8_t header[AJO_PAGES_HEADER_BYTES] = {0}, page_number[8];
	uint8_t parent_hash[AJO_PAGES_PARENT_HASH];
	uint8_t *old_page = NULL, *new_page = NULL; uint64_t page, changed = 0, delta_bytes;
	int old_fd = -1, new_fd = -1, keep = 0; JSValue result = JS_EXCEPTION;
	(void)this_value; (void)magic; (void)data;
	memset(&output, 0, sizeof(output)); output.fd = -1; output.directory = -1;
	if (argc != 3) { return JS_ThrowTypeError(ctx, "diffPages requires oldPath, newPath, and deltaPath"); }
	if (ajo_fs_path_value(ctx, argv[0], "old database path", &old_path) < 0 ||
		ajo_fs_path_value(ctx, argv[1], "new database path", &new_path) < 0 ||
		ajo_fs_path_value(ctx, argv[2], "delta path", &delta_path) < 0) { goto done; }
	old_fd = ajo_fs_open_authorized(ctx, old_path, O_RDONLY | O_NONBLOCK);
	new_fd = ajo_fs_open_authorized(ctx, new_path, O_RDONLY | O_NONBLOCK);
	if (old_fd < 0 || new_fd < 0 ||
		ajo_pages_database(ctx, old_fd, "old database", &old_database) < 0 ||
		ajo_pages_database(ctx, new_fd, "new database", &new_database) < 0) { goto done; }
	if (old_database.page_size != new_database.page_size) {
		JS_ThrowTypeError(ctx, "SQLite page size changed between database images"); goto done;
	}
	if (ajo_pages_hash(ctx, old_fd, &old_database, "old database", parent_hash) < 0) { goto done; }
	old_page = malloc(old_database.page_size); new_page = malloc(old_database.page_size);
	if (!old_page || !new_page) { JS_ThrowOutOfMemory(ctx); goto done; }
	if (ajo_pages_output_open(ctx, delta_path, &output) < 0) { goto done; }
	memcpy(header, ajo_pages_magic, sizeof(ajo_pages_magic));
	ajo_pages_put32(header + 8, old_database.page_size);
	ajo_pages_put64(header + 12, old_database.page_count);
	ajo_pages_put64(header + 20, new_database.page_count);
	memcpy(header + 36, parent_hash, sizeof(parent_hash));
	if (ajo_pages_write(ctx, output.fd, header, sizeof(header), "page delta") < 0) { goto done; }
	for (page = 1; page <= new_database.page_count; page++) {
		off_t offset = (off_t)((page - 1) * (uint64_t)old_database.page_size);
		if (ajo_pages_read(ctx, new_fd, new_page, old_database.page_size, offset, "new database") < 0) { goto done; }
		if (page <= old_database.page_count) {
			if (ajo_pages_read(ctx, old_fd, old_page, old_database.page_size, offset, "old database") < 0) { goto done; }
			if (!memcmp(old_page, new_page, old_database.page_size)) { continue; }
		}
		ajo_pages_put64(page_number, page);
		if (ajo_pages_write(ctx, output.fd, page_number, sizeof(page_number), "page delta") < 0 ||
			ajo_pages_write(ctx, output.fd, new_page, old_database.page_size, "page delta") < 0) { goto done; }
		changed++;
	}
	ajo_pages_put64(page_number, changed);
	if (ajo_pages_pwrite(ctx, output.fd, page_number, sizeof(page_number), 28, "page delta header") < 0 ||
		ajo_pages_unchanged(ctx, old_fd, &old_database, "old database") < 0 ||
		ajo_pages_unchanged(ctx, new_fd, &new_database, "new database") < 0 ||
		ajo_pages_close(ctx, &old_fd, "old database") < 0 ||
		ajo_pages_close(ctx, &new_fd, "new database") < 0 ||
		ajo_pages_output_finish(ctx, &output) < 0) { goto done; }
	delta_bytes = AJO_PAGES_HEADER_BYTES + changed * ((uint64_t)old_database.page_size + 8);
	result = JS_NewObject(ctx);
	if (JS_IsException(result) ||
		ajo_pages_set(ctx, result, "pageSize", JS_NewInt32(ctx, (int32_t)old_database.page_size)) < 0 ||
		ajo_pages_set(ctx, result, "oldPages", JS_NewInt64(ctx, (int64_t)old_database.page_count)) < 0 ||
		ajo_pages_set(ctx, result, "newPages", JS_NewInt64(ctx, (int64_t)new_database.page_count)) < 0 ||
		ajo_pages_set(ctx, result, "changedPages", JS_NewInt64(ctx, (int64_t)changed)) < 0 ||
		ajo_pages_set(ctx, result, "deltaBytes", JS_NewInt64(ctx, (int64_t)delta_bytes)) < 0) {
		JS_FreeValue(ctx, result); result = JS_EXCEPTION; goto done;
	}
	keep = 1;
done:
	if (old_fd >= 0) { close(old_fd); } if (new_fd >= 0) { close(new_fd); }
	ajo_pages_output_close(&output, keep); free(old_page); free(new_page);
	free(old_path); free(new_path); free(delta_path); return result;
}

/* Borrows argv/data; a successful output is create-only, file-synced, and directory-synced. */
JSValue ajo_apply_pages(JSContext *ctx, JSValueConst this_value, int argc,
	JSValueConst *argv, int magic, JSValueConst *data) {
	char *old_path = NULL, *delta_path = NULL, *output_path = NULL;
	AjoPagesDatabase old_database, delta_state; AjoPagesOutput output; struct stat delta_metadata;
	uint8_t header[AJO_PAGES_HEADER_BYTES], page_number[8], *page = NULL;
	uint8_t parent_hash[AJO_PAGES_PARENT_HASH];
	uint64_t old_pages, new_pages, changed, expected, record, previous = 0, growth;
	uint32_t page_size; int old_fd = -1, delta_fd = -1, keep = 0;
	(void)this_value; (void)magic; (void)data;
	memset(&delta_state, 0, sizeof(delta_state));
	memset(&output, 0, sizeof(output)); output.fd = -1; output.directory = -1;
	if (argc != 3) { return JS_ThrowTypeError(ctx, "applyPages requires oldPath, deltaPath, and outputPath"); }
	if (ajo_fs_path_value(ctx, argv[0], "old database path", &old_path) < 0 ||
		ajo_fs_path_value(ctx, argv[1], "delta path", &delta_path) < 0 ||
		ajo_fs_path_value(ctx, argv[2], "output database path", &output_path) < 0) { goto done; }
	old_fd = ajo_fs_open_authorized(ctx, old_path, O_RDONLY | O_NONBLOCK);
	delta_fd = ajo_fs_open_authorized(ctx, delta_path, O_RDONLY | O_NONBLOCK);
	if (old_fd < 0 || delta_fd < 0 ||
		ajo_pages_database(ctx, old_fd, "old database", &old_database) < 0) { goto done; }
	if (fstat(delta_fd, &delta_metadata) < 0) {
		JS_ThrowInternalError(ctx, "cannot inspect page delta: %s", strerror(errno)); goto done;
	}
	delta_state.metadata = delta_metadata;
	if (!S_ISREG(delta_metadata.st_mode) || delta_metadata.st_size < AJO_PAGES_HEADER_BYTES) {
		JS_ThrowTypeError(ctx, "page delta must be a regular file with a complete header"); goto done;
	}
	if (ajo_pages_read(ctx, delta_fd, header, sizeof(header), 0, "page delta") < 0) { goto done; }
	if (memcmp(header, ajo_pages_magic, sizeof(ajo_pages_magic))) {
		JS_ThrowTypeError(ctx, "page delta has invalid magic or version"); goto done;
	}
	page_size = ajo_pages_be32(header + 8); old_pages = ajo_pages_be64(header + 12);
	new_pages = ajo_pages_be64(header + 20); changed = ajo_pages_be64(header + 28);
	if (page_size != old_database.page_size || old_pages != old_database.page_count) {
		JS_ThrowTypeError(ctx, "page delta parent shape does not match the old database"); goto done;
	}
	if (ajo_pages_hash(ctx, old_fd, &old_database, "old database", parent_hash) < 0) { goto done; }
	if (memcmp(header + 36, parent_hash, sizeof(parent_hash))) {
		JS_ThrowTypeError(ctx, "page delta parent hash mismatch"); goto done;
	}
	if (!new_pages || new_pages > AJO_PAGES_SQLITE_LIMIT || changed > new_pages) {
		JS_ThrowRangeError(ctx, "page delta counts are outside SQLite limits"); goto done;
	}
	if (changed > (UINT64_MAX - AJO_PAGES_HEADER_BYTES) / ((uint64_t)page_size + 8)) {
		JS_ThrowRangeError(ctx, "page delta length overflows"); goto done;
	}
	expected = AJO_PAGES_HEADER_BYTES + changed * ((uint64_t)page_size + 8);
	if (expected > INT64_MAX) {
		JS_ThrowRangeError(ctx, "page delta length overflows"); goto done;
	}
	if ((uint64_t)delta_metadata.st_size != expected) {
		JS_ThrowTypeError(ctx, "page delta has a non-canonical length"); goto done;
	}
	page = malloc(page_size); if (!page) { JS_ThrowOutOfMemory(ctx); goto done; }
	if (ajo_pages_output_open(ctx, output_path, &output) < 0) { goto done; }
	for (record = 1; record <= (old_pages < new_pages ? old_pages : new_pages); record++) {
		off_t offset = (off_t)((record - 1) * (uint64_t)page_size);
		if (ajo_pages_read(ctx, old_fd, page, page_size, offset, "old database") < 0 ||
			ajo_pages_pwrite(ctx, output.fd, page, page_size, offset, "output database") < 0) { goto done; }
	}
	growth = old_pages + 1;
	for (record = 0; record < changed; record++) {
		off_t offset = (off_t)(AJO_PAGES_HEADER_BYTES + record * ((uint64_t)page_size + 8));
		uint64_t number;
		if (ajo_pages_read(ctx, delta_fd, page_number, sizeof(page_number), offset, "page delta") < 0) { goto done; }
		number = ajo_pages_be64(page_number);
		if (!number || number > new_pages || number <= previous) {
			JS_ThrowTypeError(ctx, "page delta records are not strictly increasing and in range"); goto done;
		}
		if (number > old_pages && number != growth++) {
			JS_ThrowTypeError(ctx, "page delta omits a grown database page"); goto done;
		}
		if (ajo_pages_read(ctx, delta_fd, page, page_size, offset + 8, "page delta") < 0 ||
			ajo_pages_pwrite(ctx, output.fd, page, page_size,
				(off_t)((number - 1) * (uint64_t)page_size), "output database") < 0) { goto done; }
		previous = number;
	}
	if (new_pages > old_pages && growth != new_pages + 1) {
		JS_ThrowTypeError(ctx, "page delta omits a grown database page"); goto done;
	}
	if (new_pages > (uint64_t)INT64_MAX / page_size) {
		JS_ThrowRangeError(ctx, "output database length overflows"); goto done;
	}
	if (ftruncate(output.fd, (off_t)(new_pages * (uint64_t)page_size)) < 0) {
		JS_ThrowInternalError(ctx, "cannot set output database length: %s", strerror(errno)); goto done;
	}
	if (ajo_pages_unchanged(ctx, old_fd, &old_database, "old database") < 0 ||
		ajo_pages_unchanged(ctx, delta_fd, &delta_state, "page delta") < 0 ||
		ajo_pages_close(ctx, &old_fd, "old database") < 0 ||
		ajo_pages_close(ctx, &delta_fd, "page delta") < 0 ||
		ajo_pages_output_finish(ctx, &output) < 0) { goto done; }
	keep = 1;
done:
	if (old_fd >= 0) { close(old_fd); } if (delta_fd >= 0) { close(delta_fd); }
	ajo_pages_output_close(&output, keep); free(page);
	free(old_path); free(delta_path); free(output_path);
	return keep ? JS_UNDEFINED : JS_EXCEPTION;
}
