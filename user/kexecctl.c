#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define LINUX_REBOOT_CMD_KEXEC 0x45584543

static int dev_kexec_ioctl(unsigned long cmd, void *arg)
{
	int fd, ret;

	fd = open("/dev/kexec", O_RDONLY);
	if (fd < 0) {
		perror("open /dev/kexec");
		return 1;
	}

	ret = ioctl(fd, cmd, arg);
	if (ret < 0) {
		perror("ioctl /dev/kexec");
		close(fd);
		return 1;
	}

	close(fd);
	return 0;
}

static void usage(const char *argv0)
{
	fprintf(stderr, "usage: %s <exec|unload>\n", argv0);
}

int main(int argc, char **argv)
{
	struct {
		unsigned long entry;
		unsigned long nr_segs;
		void *segs;
		unsigned long flags;
	} unload = { 0 };

	if (argc != 2) {
		usage(argv[0]);
		return 2;
	}

	if (!strcmp(argv[1], "exec"))
		return dev_kexec_ioctl(LINUX_REBOOT_CMD_KEXEC, NULL);

	if (!strcmp(argv[1], "unload"))
		return dev_kexec_ioctl(LINUX_REBOOT_CMD_KEXEC - 1, &unload);

	usage(argv[0]);
	return 2;
}
