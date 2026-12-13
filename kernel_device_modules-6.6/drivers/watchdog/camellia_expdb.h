/* SPDX-License-Identifier: GPL-2.0 */
/* Private to the opt-in MT6833 boot diagnostic. Only run from process context. */
#include <linux/bio.h>
#include <linux/blkdev.h>
#include <linux/crc32.h>
#include <linux/kmsg_dump.h>
#include <linux/sizes.h>
#include <linux/vmalloc.h>
#include <scsi/scsi_host.h>
#include <scsi/scsi_device.h>

#define CAM_LOG_MAGIC "CAM73EXPDBv1"
#define CAM_LOG_SIZE SZ_2M
#define CAM_LOG_HEADER SZ_4K

struct cam_log_header {
	char magic[16];
	__le32 bytes;
	__le32 crc;
	__le64 boot_ns;
	__le32 slot;
	__le32 header_crc;
};

static u32 cam_log_crc(const void *buf, size_t len)
{
	return crc32_le(~0U, buf, len) ^ ~0U;
}

static bool cam_log_owned(void *buf, unsigned int slot)
{
	struct cam_log_header *h = buf;
	u32 len = le32_to_cpu(h->bytes);

	return !memcmp(h->magic, CAM_LOG_MAGIC, sizeof(CAM_LOG_MAGIC)) &&
		le32_to_cpu(h->slot) == slot && len && len <= CAM_LOG_SIZE - CAM_LOG_HEADER &&
		le32_to_cpu(h->header_crc) ==
			cam_log_crc(h, offsetof(struct cam_log_header, header_crc)) &&
		le32_to_cpu(h->crc) == cam_log_crc(buf + CAM_LOG_HEADER, len) &&
		!memchr_inv(buf + sizeof(*h), 0, CAM_LOG_HEADER - sizeof(*h)) &&
		!memchr_inv(buf + CAM_LOG_HEADER + len, 0, CAM_LOG_SIZE - CAM_LOG_HEADER - len);
}

static int cam_log_io(struct block_device *bdev, u64 off, void *buf,
		      size_t size, enum req_op op)
{
	while (size) {
		unsigned int n = min_t(size_t, size, SZ_64K);
		struct bio *bio = bio_alloc(bdev, DIV_ROUND_UP(n, PAGE_SIZE),
					    op | REQ_SYNC, GFP_NOIO);
		int ret;

		if (!bio)
			return -ENOMEM;
		bio->bi_iter.bi_sector = off >> SECTOR_SHIFT;
		if (!bio_add_vmalloc(bio, buf, n)) {
			bio_put(bio);
			return -EIO;
		}
		ret = submit_bio_wait(bio);
		bio_put(bio);
		if (ret)
			return ret;
		if (op == REQ_OP_READ)
			invalidate_kernel_vmap_range(buf, n);
		buf += n;
		off += n;
		size -= n;
	}
	return 0;
}

static bool cam_is_expdb(struct block_device *bdev)
{
	return bdev_is_partition(bdev) && bdev->bd_meta_info &&
		!memcmp(bdev->bd_meta_info->volname, "expdb", sizeof("expdb")) &&
		bdev_nr_bytes(bdev) == 40ULL * SZ_1M &&
		bdev_logical_block_size(bdev) <= CAM_LOG_HEADER && !bdev_read_only(bdev);
}

static int cam_match_part(struct device *dev, void *data)
{
	dev_t *id = data;

	if (dev->class && !strcmp(dev->class->name, "block") &&
	    dev->type && !strcmp(dev->type->name, "partition") &&
	    cam_is_expdb(dev_to_bdev(dev))) {
		*id = dev->devt;
		return 1;
	}
	return 0;
}

static int cam_find_disk(struct device *dev, void *data)
{
	if (dev->class && !strcmp(dev->class->name, "block") &&
	    dev->type && !strcmp(dev->type->name, "disk"))
		return device_for_each_child(dev, data, cam_match_part);
	return 0;
}

/* First-stage init may not have created the by-name link yet. Never
 * assume a disk letter or GPT partition number. Recheck after opening.
 */
static struct file *cam_open_expdb(void)
{
	blk_mode_t mode = BLK_OPEN_READ | BLK_OPEN_WRITE;
	struct file *file;
	dev_t id = 0;

	file = bdev_file_open_by_path("/dev/block/by-name/expdb", mode, NULL, NULL);
	if (!IS_ERR(file) || PTR_ERR(file) != -ENOENT)
		return file;
	for (unsigned int n = 0; n < 4 && !id; n++) {
		struct Scsi_Host *host = scsi_host_lookup(n);
		struct scsi_device *sdev;

		if (!host)
			continue;
		shost_for_each_device(sdev, host) {
			if (device_for_each_child(&sdev->sdev_gendev, &id, cam_find_disk)) {
				scsi_device_put(sdev);
				break;
			}
		}
		scsi_host_put(host);
	}
	if (!id)
		return ERR_PTR(-ENODEV);
	return bdev_file_open_by_dev(id, mode, NULL, NULL);
}

static int cam_save_log(unsigned int slot, bool android_logs)
{
	struct kmsg_dump_iter iter;
	struct cam_log_header *h;
	struct block_device *bdev;
	struct file *file;
	size_t len;
	void *buf;
	u64 off = (slot ? 28ULL : 24ULL) * SZ_1M;
	int ret = -ENODEV;
	u32 crc;

	file = cam_open_expdb();
	if (IS_ERR(file))
		return PTR_ERR(file);
	bdev = file_bdev(file);
	if (!cam_is_expdb(bdev))
		goto put;
	buf = vzalloc(CAM_LOG_SIZE);
	if (!buf) {
		ret = -ENOMEM;
		goto put;
	}
	ret = cam_log_io(bdev, off, buf, CAM_LOG_SIZE, REQ_OP_READ);
	if (ret)
		goto out;
	if (memchr_inv(buf, 0, CAM_LOG_SIZE) && !cam_log_owned(buf, slot)) {
		ret = -EEXIST;
		goto out;
	}
	memset(buf, 0, CAM_LOG_SIZE);
	h = buf;
	kmsg_dump_rewind(&iter);
	if (!kmsg_dump_get_buffer(&iter, true, buf + CAM_LOG_HEADER,
				  CAM_LOG_SIZE - CAM_LOG_HEADER, &len) || !len) {
		ret = -ENODATA;
		goto out;
	}
	if (android_logs && len + SZ_4K < CAM_LOG_SIZE - CAM_LOG_HEADER)
		len += cam_logcat(buf + CAM_LOG_HEADER + len,
				  CAM_LOG_SIZE - CAM_LOG_HEADER - len);
	memset(buf + CAM_LOG_HEADER + len, 0, CAM_LOG_SIZE - CAM_LOG_HEADER - len);
	memcpy(h->magic, CAM_LOG_MAGIC, sizeof(CAM_LOG_MAGIC));
	h->bytes = cpu_to_le32(len);
	crc = cam_log_crc(buf + CAM_LOG_HEADER, len);
	h->crc = cpu_to_le32(crc);
	h->boot_ns = cpu_to_le64(ktime_get_boottime_ns());
	h->slot = cpu_to_le32(slot);
	h->header_crc = cpu_to_le32(cam_log_crc(h, offsetof(struct cam_log_header, header_crc)));

	/* Publish the header only after the entire payload is durable. */
	ret = cam_log_io(bdev, off + CAM_LOG_HEADER, buf + CAM_LOG_HEADER,
			 CAM_LOG_SIZE - CAM_LOG_HEADER, REQ_OP_WRITE);
	if (!ret)
		ret = blkdev_issue_flush(bdev);
	if (!ret)
		ret = cam_log_io(bdev, off, buf, CAM_LOG_HEADER, REQ_OP_WRITE);
	if (!ret)
		ret = blkdev_issue_flush(bdev);
	if (!ret) {
		memset(buf, 0, CAM_LOG_SIZE);
		ret = cam_log_io(bdev, off, buf, CAM_LOG_SIZE, REQ_OP_READ);
		if (!ret && (!cam_log_owned(buf, slot) || le32_to_cpu(h->crc) != crc))
			ret = -EIO;
	}
out:
	vfree(buf);
put:
	bdev_fput(file);
	return ret;
}
