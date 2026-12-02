#define _GNU_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <unistd.h>

/* Runs a command as on a kernel without openat2 (before Linux 5.6), so every
   confined open takes the realpath fallback. The classic BPF and seccomp ABI
   values are local because the builder has no linux-headers. */
typedef struct { uint16_t code; uint8_t jt, jf; uint32_t k; } Filter;
typedef struct { unsigned short length; const Filter *filter; } Program;

int main(int argc, char **argv)
{
	static const Filter filter[] = {
		{0x20, 0, 0, 0}, /* load the syscall number */
		{0x15, 0, 1, SYS_openat2}, /* openat2: fail with ENOSYS */
		{0x06, 0, 0, 0x00050000 | ENOSYS},
		{0x06, 0, 0, 0x7fff0000}, /* everything else: allow */
	};
	const Program program = {sizeof(filter) / sizeof(*filter), filter};
	if (argc < 2) { fputs("usage: no-openat2 COMMAND [ARGUMENT...]\n", stderr); return 2; }
	if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) < 0 || prctl(PR_SET_SECCOMP, 2, &program) < 0) {
		perror("no-openat2: seccomp"); return 1;
	}
	if (syscall(SYS_openat2, AT_FDCWD, ".", NULL, 0) >= 0 || errno != ENOSYS) {
		fputs("no-openat2: openat2 is still available\n", stderr); return 1;
	}
	execv(argv[1], argv + 1);
	perror("no-openat2: exec"); return 1;
}
