#ifndef AJO_IO_H
#define AJO_IO_H

#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <sys/stat.h>
#include <unistd.h>

/* Borrowed descriptors and buffers throughout; nothing here retains them. */

/* Reads up to length bytes at offset; a short count means end of file.
   Returns the count, or -1 with errno. */
static inline ssize_t ajo_read_at(int fd, void *buffer, size_t length, off_t offset) {
	char *bytes = buffer; size_t done = 0; ssize_t count;
	while (done < length) {
		do { count = pread(fd, bytes + done, length - done, offset + (off_t)done); } while (count < 0 && errno == EINTR);
		if (count < 0) { return -1; }
		if (!count) { break; }
		done += (size_t)count;
	}
	return (ssize_t)done;
}

/* Writes every byte at offset, or at the file position when offset is -1. */
static inline int ajo_write_all(int fd, const void *buffer, size_t length, off_t offset) {
	const char *bytes = buffer; size_t done = 0; ssize_t count;
	while (done < length) {
		do {
			count = offset < 0 ? write(fd, bytes + done, length - done) :
				pwrite(fd, bytes + done, length - done, offset + (off_t)done);
		} while (count < 0 && errno == EINTR);
		if (count <= 0) { if (!count) { errno = EIO; } return -1; }
		done += (size_t)count;
	}
	return 0;
}

/* A durability barrier must complete, so EINTR retries instead of skipping it. */
static inline int ajo_fsync(int fd) {
	int result; do { result = fsync(fd); } while (result < 0 && errno == EINTR); return result;
}

/* Creates a private output that must not exist yet; returns an owned fd. */
static inline int ajo_output_create(int directory, const char *base, int read_write) {
	return openat(directory, base, (read_write ? O_RDWR : O_WRONLY) | O_CREAT | O_EXCL |
		O_CLOEXEC | O_NOFOLLOW, 0600);
}

/* Consumes fd: syncs the file, closes it, then syncs the directory entry. */
static inline int ajo_output_finish(int fd, int directory) {
	int saved;
	if (ajo_fsync(fd) < 0) { saved = errno; close(fd); errno = saved; return -1; }
	if (close(fd) < 0) { return -1; }
	return ajo_fsync(directory);
}

/* Removes a partial output and syncs its directory; errno names a failed unlink. */
static inline int ajo_output_abort(int directory, const char *base) {
	if (unlinkat(directory, base, 0) < 0) { return -1; }
	ajo_fsync(directory); return 0;
}

/* The same inode, unchanged in size, content time and metadata time. */
static inline int ajo_same_file(const struct stat *left, const struct stat *right) {
	return left->st_dev == right->st_dev && left->st_ino == right->st_ino &&
		left->st_size == right->st_size &&
		left->st_mtim.tv_sec == right->st_mtim.tv_sec && left->st_mtim.tv_nsec == right->st_mtim.tv_nsec &&
		left->st_ctim.tv_sec == right->st_ctim.tv_sec && left->st_ctim.tv_nsec == right->st_ctim.tv_nsec;
}

#endif
