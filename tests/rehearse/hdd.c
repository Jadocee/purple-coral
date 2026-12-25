/* A file that answers as a hard disk would, for a loop device to stand on.
 *
 *   hdd IMAGE MOUNTPOINT    serves IMAGE as MOUNTPOINT/disk until unmounted
 *
 * The machine a rehearsal runs on has an SSD, and the VMs' data disk is a thin
 * volume on the host's HDD. This speaks FUSE to the kernel and makes each
 * request take what a 7200 rpm disk would: a write is held in the disk's
 * cache, a read and a flush move the arm. What a flush writes is taken in the
 * order that costs least, as a disk with a queue does. Nothing is slower than
 * the arm: QEMU, LVM's own metadata and the pool's other volumes are left out,
 * so a real one is slower still. The totals are written to stderr at the end,
 * and on SIGUSR1.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/falloc.h>
#include <linux/fuse.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <time.h>
#include <unistd.h>

#define ROTATION 8.333e-3           /* 7200 rpm */
#define TRACK (1 << 20)             /* a track's bytes, near enough */
#define RATE (double)(TRACK / ROTATION * 1.3) /* 160 MB/s, heads switching included */
#define SETTLE 0.8e-3               /* the shortest seek */
#define STROKE 8.0e-3               /* what a seek across a whole disk adds */
#define DISK 2e12                   /* the whole disk, of which the volume is a part */
#define CACHED 60e-6                /* a request the disk's memory answers */
#define CACHE (64 << 20)            /* the disk's memory */
#define MAX_WRITE (1 << 20)

static int fuse, image;
static struct stat about;
static double arm;                  /* where the head is, a byte offset */
static double clock_now;            /* the disk's own time: never ahead of the real one by more than it sleeps */
static struct { off_t at; size_t len; } dirty[1 << 16];
static size_t dirties, dirty_bytes;
static struct { unsigned long reads, writes, flushes, extents; double read_s, flush_s; } sum;
static volatile sig_atomic_t tell;

static double now(void) {
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}
static void until(double when) {
	double left = when - now();
	if (left > 20e-6) {
		struct timespec t = { (time_t)left, (long)((left - (time_t)left) * 1e9) };
		nanosleep(&t, NULL);
	}
}
/* The time from t to the head standing over at: none where it is there. */
static double reach(double t, off_t at) {
	double apart = fabs(at - arm), wait;
	if (at == (off_t)arm) return 0;
	double seek = apart < TRACK ? 0 : SETTLE + STROKE * sqrt(apart / DISK);
	double angle = fmod((t + seek) / ROTATION, 1), target = fmod((double)at / TRACK, 1);
	wait = target - angle;
	if (wait < 0) wait += 1;
	return seek + wait * ROTATION;
}
static double move(double t, off_t at, size_t len) {
	t += reach(t, at) + len / RATE;
	arm = at + len;
	return t;
}
static int by_offset(const void *a, const void *b) {
	off_t x = *(const off_t *)a, y = *(const off_t *)b;
	return (x > y) - (x < y);
}
/* What the disk's memory holds, written: neighbours as one, then the nearest
 * in time of the next few each time, as a queue of 32 lets a disk choose. */
static double destage(double t) {
	size_t n = 0, i, best;
	qsort(dirty, dirties, sizeof *dirty, by_offset);
	for (i = 0; i < dirties; i++) {
		if (n && dirty[i].at <= dirty[n - 1].at + (off_t)dirty[n - 1].len) {
			off_t end = dirty[i].at + dirty[i].len, had = dirty[n - 1].at + dirty[n - 1].len;
			if (end > had) dirty[n - 1].len += end - had;
		} else dirty[n++] = dirty[i];
	}
	sum.extents += n;
	while (n) {
		double least = 1e9;
		for (best = i = 0; i < n && i < 32; i++) {
			double cost = reach(t, dirty[i].at);
			if (cost < least) least = cost, best = i;
		}
		t = move(t, dirty[best].at, dirty[best].len);
		memmove(dirty + best, dirty + best + 1, (--n - best) * sizeof *dirty);
	}
	dirties = dirty_bytes = 0;
	return t;
}

static void totals(void) {
	fprintf(stderr, "%lu reads in %.1f s of the disk's time, %lu writes, %lu flushes of %lu extents in %.1f s\n",
		sum.reads, sum.read_s, sum.writes, sum.flushes, sum.extents, sum.flush_s);
}
static void asked(int s) { (void)s; tell = 1; }

static void answer(const struct fuse_in_header *in, int error, const void *data, size_t len) {
	struct fuse_out_header out = { .len = sizeof out + (error ? 0 : len), .error = -error, .unique = in->unique };
	struct iovec v[2] = { { &out, sizeof out }, { (void *)data, len } };
	(void)!writev(fuse, v, error || !len ? 1 : 2);
}
static void attributes(struct fuse_attr *a, int root) {
	memset(a, 0, sizeof *a);
	a->ino = root ? 1 : 2;
	a->mode = root ? S_IFDIR | 0755 : S_IFREG | 0600;
	a->nlink = 1;
	a->size = root ? 0 : about.st_size;
	a->blocks = a->size / 512;
	a->blksize = 4096;
}

int main(int argc, char **argv) {
	static char buffer[MAX_WRITE + 65536], data[MAX_WRITE];
	char options[128];
	struct sigaction act = { .sa_handler = asked };
	if (argc != 3) { fprintf(stderr, "usage: hdd IMAGE MOUNTPOINT\n"); return 2; }
	if ((image = open(argv[1], O_RDWR | O_CLOEXEC)) < 0 || fstat(image, &about) || (fuse = open("/dev/fuse", O_RDWR | O_CLOEXEC)) < 0) { perror(argv[1]); return 1; }
	snprintf(options, sizeof options, "fd=%d,rootmode=40000,user_id=0,group_id=0,allow_other", fuse);
	if (mount("hdd", argv[2], "fuse", MS_NOSUID | MS_NODEV, options)) { perror(argv[2]); return 1; }
	sigaction(SIGUSR1, &act, NULL);
	clock_now = now();
	for (;;) {
		ssize_t got = read(fuse, buffer, sizeof buffer);
		if (tell) { tell = 0; totals(); }
		if (got < 0) {
			if (errno == EINTR || errno == EAGAIN || errno == ENOENT) continue;
			break;                  /* unmounted */
		}
		struct fuse_in_header *in = (void *)buffer;
		void *arg = buffer + sizeof *in;
		double t = now();
		if (clock_now > t) t = clock_now;
		switch (in->opcode) {
		case FUSE_INIT: {
			struct fuse_init_in *i = arg;
			struct fuse_init_out o = { .major = 7, .minor = 31, .max_readahead = i->max_readahead,
				.flags = FUSE_BIG_WRITES | FUSE_MAX_PAGES | FUSE_ASYNC_READ, .max_background = 64, .congestion_threshold = 48,
				.max_write = MAX_WRITE, .time_gran = 1, .max_pages = MAX_WRITE / 4096 };
			answer(in, 0, &o, sizeof o);
			break;
		}
		case FUSE_LOOKUP: {
			struct fuse_entry_out o = { .nodeid = 2, .entry_valid = 3600, .attr_valid = 3600 };
			if (strcmp(arg, "disk")) { answer(in, ENOENT, NULL, 0); break; }
			attributes(&o.attr, 0);
			answer(in, 0, &o, sizeof o);
			break;
		}
		case FUSE_GETATTR: case FUSE_SETATTR: {
			struct fuse_attr_out o = { .attr_valid = 3600 };
			attributes(&o.attr, in->nodeid == 1);
			answer(in, 0, &o, sizeof o);
			break;
		}
		case FUSE_OPEN: case FUSE_OPENDIR: {
			struct fuse_open_out o = { .open_flags = in->opcode == FUSE_OPEN ? FOPEN_DIRECT_IO : 0 };
			answer(in, 0, &o, sizeof o);
			break;
		}
		case FUSE_READ: {
			struct fuse_read_in *r = arg;
			ssize_t n = pread(image, data, r->size < MAX_WRITE ? r->size : MAX_WRITE, r->offset);
			clock_now = move(t, r->offset, n > 0 ? n : 0);
			sum.reads++, sum.read_s += clock_now - t;
			until(clock_now);
			answer(in, n < 0 ? errno : 0, data, n < 0 ? 0 : n);
			break;
		}
		case FUSE_WRITE: {
			struct fuse_write_in *w = arg;
			ssize_t n = pwrite(image, (char *)arg + sizeof *w, w->size, w->offset);
			struct fuse_write_out o = { .size = n < 0 ? 0 : n };
			clock_now = t + CACHED;
			sum.writes++;
			if (dirties && dirty[dirties - 1].at + (off_t)dirty[dirties - 1].len == (off_t)w->offset) dirty[dirties - 1].len += w->size;
			else dirty[dirties].at = w->offset, dirty[dirties++].len = w->size;
			dirty_bytes += w->size;
			if (dirty_bytes > CACHE || dirties == sizeof dirty / sizeof *dirty) clock_now = destage(clock_now);
			until(clock_now);
			answer(in, n < 0 ? errno : 0, &o, sizeof o);
			break;
		}
		case FUSE_FSYNC: case FUSE_FLUSH:
			if (in->opcode == FUSE_FSYNC) {
				clock_now = destage(t + CACHED);
				sum.flushes++, sum.flush_s += clock_now - t;
				until(clock_now);
			}
			answer(in, 0, NULL, 0);
			break;
		case FUSE_FALLOCATE: {
			struct fuse_fallocate_in *f = arg;
			/* Zeros as a hole. btrfs compresses nothing in a file once a
			   range of it was zeroed in place, which it marks preallocated. */
			if (f->mode & FALLOC_FL_ZERO_RANGE)
				f->mode = FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE;
			answer(in, fallocate(image, f->mode, f->offset, f->length) ? errno : 0, NULL, 0);
			break;
		}
		case FUSE_STATFS: {
			struct fuse_statfs_out o = { .st = { .bsize = 4096, .frsize = 4096, .namelen = 255 } };
			answer(in, 0, &o, sizeof o);
			break;
		}
		case FUSE_RELEASE: case FUSE_RELEASEDIR: case FUSE_ACCESS:
			answer(in, 0, NULL, 0);
			break;
		case FUSE_FORGET: case FUSE_BATCH_FORGET: case FUSE_INTERRUPT:
			break;
		case FUSE_DESTROY:
			answer(in, 0, NULL, 0);
			totals();
			return 0;
		default:
			answer(in, ENOSYS, NULL, 0);
		}
	}
	totals();
	return 0;
}
