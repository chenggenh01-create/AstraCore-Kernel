/* SPDX-License-Identifier: GPL-2.0 */
#ifndef __CAMELLIA_HBM_H
#define __CAMELLIA_HBM_H

#include <linux/device.h>
#include <linux/kobject.h>
#include <linux/platform_device.h>

enum backlight_hbm_mode {
	HBM_MODE_UN_SET,
	HBM_MODE_DEFAULT = 1,
	HBM_MODE_LEVEL1,
	HBM_MODE_LEVEL2,
	HBM_MODE_LEVEL_MAX
};

extern int camellia_bklic_id(void);

static inline struct device *camellia_hbm_add(const struct device_attribute *attr)
{
	struct device *dev;

	dev = bus_find_device_by_name(&platform_bus_type, NULL,
				      "14000000.dispsys_config");
	if (!dev)
		return NULL;
	if (device_create_file(dev, attr)) {
		put_device(dev);
		return NULL;
	}
	kobject_uevent(&dev->kobj, KOBJ_CHANGE);
	return dev;
}

static inline void camellia_hbm_remove(struct device *dev,
				       const struct device_attribute *attr)
{
	if (!dev)
		return;
	device_remove_file(dev, attr);
	put_device(dev);
}

#endif
