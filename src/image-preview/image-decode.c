/*
 image-decode.c : decode the images of the preview, with stb_image

    Copyright (C) 2026 the Shellter team

    This program is free software; you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation; either version 2 of the License, or
    (at your option) any later version.

 The images come from URLs that other people post, so this is the one
 place erssi decodes untrusted binary data. It is a file of its own so that
 the fuzz target (src/fe-fuzz/image-preview) runs the decoder exactly as
 the preview builds it: the same formats and the same limits.
*/

#include "irssi-config.h"
#include <irssi/src/image-preview/image-decode.h>

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

#ifdef HAVE_CAPSICUM
#include <sys/capsicum.h>
#endif

#ifdef __linux__
#include <sys/prctl.h>
#include <sys/syscall.h>
#if defined(__has_include)
#if __has_include(<linux/landlock.h>)
#include <linux/landlock.h>
#define HAVE_LANDLOCK 1
#endif
#endif
#endif

/* STB image for loading - single header library */
#define STB_IMAGE_IMPLEMENTATION
/* A small file can declare a huge image: refuse it instead of allocating
 * gigabytes on the main loop */
#define STBI_MAX_DIMENSIONS 8192
#define STBI_ONLY_JPEG
#define STBI_ONLY_PNG
#define STBI_ONLY_GIF
#define STBI_ONLY_BMP
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#include "stb_image.h"

static int too_large(int width, int height, int wide)
{
	return width <= 0 || height <= 0 ||
	       (long long) width * height >
	           (wide ? IMAGE_DECODE_MAX_PIXELS_16BIT : IMAGE_DECODE_MAX_PIXELS);
}

unsigned char *image_decode_file(FILE *fp, int *width, int *height, int *channels,
                                 const char **why)
{
	unsigned char *pixels;

	/* the header first: only an image of a size we accept is decoded */
	if (!stbi_info_from_file(fp, width, height, channels) ||
	    too_large(*width, *height, stbi_is_16_bit_from_file(fp))) {
		*why = "unknown format or too large";
		return NULL;
	}
	pixels = stbi_load_from_file(fp, width, height, channels, 4);
	if (pixels == NULL)
		*why = stbi_failure_reason();
	return pixels;
}

unsigned char *image_decode_memory(const unsigned char *data, size_t len, int *width,
                                   int *height, int *channels, const char **why)
{
	unsigned char *pixels;

	if (len == 0 || len > INT_MAX ||
	    !stbi_info_from_memory(data, (int) len, width, height, channels) ||
	    too_large(*width, *height, stbi_is_16_bit_from_memory(data, (int) len))) {
		*why = "unknown format or too large";
		return NULL;
	}
	pixels = stbi_load_from_memory(data, (int) len, width, height, channels, 4);
	if (pixels == NULL)
		*why = stbi_failure_reason();
	return pixels;
}

void image_decode_free(unsigned char *pixels)
{
	stbi_image_free(pixels);
}

typedef struct {
	int32_t ok;
	int32_t width;
	int32_t height;
	int32_t channels;
} IMAGE_DECODE_HDR;

static int write_all_fd(int fd, const void *buf, size_t len)
{
	const unsigned char *p = (const unsigned char *) buf;
	size_t left = len;

	while (left > 0) {
		ssize_t n = write(fd, p, left);
		if (n < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if (n == 0)
			return -1;
		p += (size_t) n;
		left -= (size_t) n;
	}
	return 0;
}

static int read_all_fd(int fd, void *buf, size_t len)
{
	unsigned char *p = (unsigned char *) buf;
	size_t left = len;

	while (left > 0) {
		ssize_t n = read(fd, p, left);
		if (n < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if (n == 0)
			return -1;
		p += (size_t) n;
		left -= (size_t) n;
	}
	return 0;
}

static void enter_decoder_sandbox(int in_fd, int out_fd)
{
	struct rlimit rl;

	/* Close every descriptor above stderr except in_fd and out_fd so the
	 * child holds no IRC sockets, TLS state, or config files. */
	{
		long maxfd = sysconf(_SC_OPEN_MAX);
		int fd;

		if (maxfd < 0 || maxfd > 4096)
			maxfd = 4096;
		for (fd = 3; fd < (int) maxfd; fd++) {
			if (fd != in_fd && fd != out_fd)
				close(fd);
		}
	}

#ifdef __linux__
	(void) prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0);
#ifdef HAVE_LANDLOCK
	/* Deny-all filesystem Landlock ruleset (must run before RLIMIT_NOFILE=0
	 * because landlock_create_ruleset() returns a ruleset fd). */
	{
		struct landlock_ruleset_attr attr;
		int ruleset_fd;

		memset(&attr, 0, sizeof(attr));
		attr.handled_access_fs =
		    LANDLOCK_ACCESS_FS_EXECUTE | LANDLOCK_ACCESS_FS_WRITE_FILE |
		    LANDLOCK_ACCESS_FS_READ_FILE | LANDLOCK_ACCESS_FS_READ_DIR |
		    LANDLOCK_ACCESS_FS_REMOVE_DIR | LANDLOCK_ACCESS_FS_REMOVE_FILE |
		    LANDLOCK_ACCESS_FS_MAKE_CHAR | LANDLOCK_ACCESS_FS_MAKE_DIR |
		    LANDLOCK_ACCESS_FS_MAKE_REG | LANDLOCK_ACCESS_FS_MAKE_SOCK |
		    LANDLOCK_ACCESS_FS_MAKE_FIFO | LANDLOCK_ACCESS_FS_MAKE_BLOCK |
		    LANDLOCK_ACCESS_FS_MAKE_SYM;
		ruleset_fd = (int) syscall(SYS_landlock_create_ruleset, &attr, sizeof(attr), 0);
		if (ruleset_fd >= 0) {
			(void) syscall(SYS_landlock_restrict_self, ruleset_fd, 0);
			close(ruleset_fd);
		}
	}
#endif
#endif

	/* Bound CPU and forbid creating new files or opening new descriptors
	 * before entering Capsicum capability mode. */
	rl.rlim_cur = 10;
	rl.rlim_max = 10;
	(void) setrlimit(RLIMIT_CPU, &rl);

	rl.rlim_cur = 0;
	rl.rlim_max = 0;
	(void) setrlimit(RLIMIT_FSIZE, &rl);
	(void) setrlimit(RLIMIT_NOFILE, &rl);

#ifdef HAVE_CAPSICUM
	{
		cap_rights_t r_in, r_out;

		cap_rights_init(&r_in, CAP_READ, CAP_FSTAT, CAP_SEEK, CAP_FCNTL);
		cap_rights_init(&r_out, CAP_WRITE);
		(void) cap_rights_limit(in_fd, &r_in);
		(void) cap_rights_limit(out_fd, &r_out);
		(void) cap_enter();
	}
#endif
}

unsigned char *image_decode_file_sandboxed(FILE *fp, int *width, int *height, int *channels,
                                           const char **why)
{
	int pfd[2];
	int src_fd;
	off_t pos;
	pid_t pid;
	IMAGE_DECODE_HDR hdr;
	unsigned char *pixels = NULL;
	size_t pixel_bytes;
	int status;

	if (fp == NULL) {
		*why = "invalid file";
		return NULL;
	}

	/* Sync stdio offset to the underlying fd before fork() */
	fflush(fp);
	pos = ftello(fp);
	src_fd = fileno(fp);
	if (src_fd < 0 || (pos >= 0 && lseek(src_fd, pos, SEEK_SET) < 0)) {
		*why = "seek failed";
		return NULL;
	}

	if (pipe(pfd) != 0) {
		*why = "pipe failed";
		return NULL;
	}

	pid = fork();
	if (pid < 0) {
		close(pfd[0]);
		close(pfd[1]);
		*why = "fork failed";
		return NULL;
	}

	if (pid == 0) {
		FILE *cfp;
		int cw = 0, ch = 0, cc = 0;
		const char *cwhy = NULL;
		unsigned char *cpx;
		IMAGE_DECODE_HDR chdr;

		close(pfd[0]);
		memset(&chdr, 0, sizeof(chdr));
		cfp = fdopen(src_fd, "rb");
		enter_decoder_sandbox(src_fd, pfd[1]);
		if (cfp != NULL) {
			cpx = image_decode_file(cfp, &cw, &ch, &cc, &cwhy);
			if (cpx != NULL && cw > 0 && ch > 0 &&
			    (long long) cw * ch <= IMAGE_DECODE_MAX_PIXELS) {
				chdr.ok = 1;
				chdr.width = cw;
				chdr.height = ch;
				chdr.channels = cc;
				if (write_all_fd(pfd[1], &chdr, sizeof(chdr)) == 0) {
					(void) write_all_fd(pfd[1], cpx,
					                    (size_t) cw * (size_t) ch * 4);
				}
				image_decode_free(cpx);
				_exit(0);
			}
			image_decode_free(cpx);
		}
		(void) write_all_fd(pfd[1], &chdr, sizeof(chdr));
		_exit(1);
	}

	/* Parent */
	close(pfd[1]);
	memset(&hdr, 0, sizeof(hdr));
	if (read_all_fd(pfd[0], &hdr, sizeof(hdr)) == 0 && hdr.ok == 1 && hdr.width > 0 &&
	    hdr.height > 0 && hdr.width <= STBI_MAX_DIMENSIONS &&
	    hdr.height <= STBI_MAX_DIMENSIONS &&
	    (long long) hdr.width * hdr.height <= IMAGE_DECODE_MAX_PIXELS) {
		pixel_bytes = (size_t) hdr.width * (size_t) hdr.height * 4;
		pixels = (unsigned char *) malloc(pixel_bytes);
		if (pixels != NULL) {
			if (read_all_fd(pfd[0], pixels, pixel_bytes) == 0) {
				*width = (int) hdr.width;
				*height = (int) hdr.height;
				*channels = (int) hdr.channels;
			} else {
				free(pixels);
				pixels = NULL;
				*why = "sandboxed decode truncated";
			}
		} else {
			*why = "out of memory";
		}
	} else {
		*why = "unknown format or too large";
	}
	close(pfd[0]);

	while (waitpid(pid, &status, 0) < 0 && errno == EINTR)
		;

	return pixels;
}
