/*
 * kexec_mod: Kexec functionality as loadable kernel module.
 *
 * Copyright (C) 2021 Fabian Mastenbroek.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 */

#define MODULE_NAME "kexec_mod"
#define pr_fmt(fmt) MODULE_NAME ": " fmt

#include <linux/module.h>
#include <linux/err.h>
#include <linux/fs.h>
#include <linux/sysfs.h>
#include <linux/device.h>
#include <linux/reboot.h>
#include <linux/uaccess.h>

#include <uapi/linux/stat.h>

#include "kexec_compat.h"
#include "kexec.h"

MODULE_LICENSE("GPL v2");
MODULE_AUTHOR("Fabian Mastenbroek <mail.fabianm@gmail.com>");
MODULE_DESCRIPTION("Kexec backport as Kernel Module");
MODULE_VERSION("1.1");

static ssize_t kexecmod_loaded_show(struct kobject *kobj,
		  		    struct kobj_attribute *attr, char *buf)
{
	extern struct kimage *kexec_image;
	return sprintf(buf, "%d\n", !!kexec_image);
}

static struct kobj_attribute kexec_loaded_attr = __ATTR(kexec_loaded, S_IRUGO, kexecmod_loaded_show, NULL);

static long kexecmod_ioctl(struct file *file, unsigned req, unsigned long arg)
{
	struct {
		unsigned long entry;
		unsigned long nr_segs;
		struct kexec_segment *segs;
		unsigned long flags;
	} ap;
	switch (req) {
	case LINUX_REBOOT_CMD_KEXEC - 1:
		if (copy_from_user(&ap, (void*)arg, sizeof ap))
			return -EFAULT;
		return sys_kexec_load(ap.entry, ap.nr_segs, ap.segs, ap.flags);
	case LINUX_REBOOT_CMD_KEXEC:
		return kernel_kexec();
	}
	return -EINVAL;
}

static const struct file_operations fops = {
	.owner = THIS_MODULE,
	.unlocked_ioctl = kexecmod_ioctl,
};

int kexec_maj;
struct class *kexec_class;
struct device *kexec_device;
dev_t kexec_dev;
static int init_reached = -1;
static int init_stage = -1;

module_param(init_reached, int, 0444);
MODULE_PARM_DESC(init_reached, "Set to 1 after kexec_mod init starts");
module_param(init_stage, int, 0444);
MODULE_PARM_DESC(init_stage, "Last completed kexec_mod init stage");
module_param(kexec_maj, int, 0444);
MODULE_PARM_DESC(kexec_maj, "Allocated /dev/kexec character-device major");

static int __init
kexecmod_init(void)
{
	int err;

	init_reached = 1;
	init_stage = 1;
	pr_err("init reached\n");

	/* Load compatibility layer */
	if ((err = kexec_compat_load()) != 0) {
		pr_err("Failed to load: %d\n", err);
		return err;
	}
	init_stage = 2;

	/* Register character device at /dev/kexec */
	kexec_maj = register_chrdev(0, "kexec", &fops);
	if (kexec_maj < 0) {
		pr_err("register_chrdev failed: %d\n", kexec_maj);
		return kexec_maj;
	}
	pr_info("registered char device major %d\n", kexec_maj);
	init_stage = 3;

	kexec_class = class_create(THIS_MODULE, "kexec");
	if (IS_ERR(kexec_class)) {
		err = PTR_ERR(kexec_class);
		pr_err("class_create failed: %d\n", err);
		goto err_unregister_chrdev;
	}
	init_stage = 4;

	kexec_dev = MKDEV(kexec_maj, 0);
	kexec_device = device_create(kexec_class, 0, kexec_dev, 0, "kexec");
	if (IS_ERR(kexec_device)) {
		err = PTR_ERR(kexec_device);
		pr_err("device_create failed: %d\n", err);
		goto err_destroy_class;
	}
	init_stage = 5;

	/* Register sysfs object */
	err = sysfs_create_file(kernel_kobj, &(kexec_loaded_attr.attr));
	if (err)
		pr_warn("sysfs_create_file(kexec_loaded) failed: %d\n", err);
	init_stage = 6;

	pr_info("Kexec functionality now available at /dev/kexec (major %d minor 0).\n",
		kexec_maj);

	return 0;

err_destroy_class:
	class_destroy(kexec_class);
err_unregister_chrdev:
	unregister_chrdev(kexec_maj, "kexec");
	return err;
}

module_init(kexecmod_init)

static void __exit
kexecmod_exit(void)
{
	pr_info("Stopping...\n");

	/* Unload compatibility layer */
	kexec_compat_unload();

	/* Destroy character device */
	device_destroy(kexec_class, kexec_dev);
	class_destroy(kexec_class);
	unregister_chrdev(kexec_maj, "kexec");

	/* Remove sysfs object */
	sysfs_remove_file(kernel_kobj, &(kexec_loaded_attr.attr));
}

module_exit(kexecmod_exit);
