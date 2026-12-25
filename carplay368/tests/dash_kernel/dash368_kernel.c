// SPDX-License-Identifier: GPL-2.0-only
/* /dev/disp, /dev/ion and /dev/fb0 as on the 368G, for a Linux 6.1 ARM64 machine without that
 * hardware, so that rx368 and worker368 run in tests exactly as they are shipped.
 *
 * It copies what the dash's own kernel (4.9.170, read from its image) does, the unkind parts too:
 *   - screen 0 has channels 0 to 3 with four layers each; 0 takes video, 1 to 3 only RGB;
 *   - reading a layer that does not exist answers 0 and leaves the struct as it was;
 *   - a buffer that cannot be used switches the layer off, and the call still answers 0;
 *   - the display keeps a buffer until the layer gets another, also when the program is gone.
 * What the hardware would do wrong without a word is written to /proc/dash368/errors: a layer
 * that does not exist, video on an RGB channel, a picture changed while it is shown.
 *
 * /sys/class/disp/disp/attr/sys  the layers that are on, in the words of the dash's kernel
 * /proc/dash368/layers      one line for every layer that is on
 * /proc/dash368/<c>.<n>     the bytes of its picture
 * /proc/dash368/refuse      write 1: buffers cannot be mapped from now on; 0: they can */
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/dma-buf.h>
#include <linux/fb.h>
#include <linux/fs.h>
#include <linux/idr.h>
#include <linux/miscdevice.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/proc_fs.h>
#include <linux/seq_file.h>
#include <linux/slab.h>
#include <linux/uaccess.h>
#include <linux/vmalloc.h>
#include <linux/workqueue.h>

/* ---- /dev/ion ---- */

struct ion_new { u64 size, align; u32 heaps, flags; s32 handle; u32 pad; };
struct ion_file { s32 handle, fd; };
struct ion_range { u64 start, end; };
struct memory { void *data; size_t size; };
static atomic_long_t memory_used = ATOMIC_LONG_INIT(0), flushed = ATOMIC_LONG_INIT(0);

static struct sg_table *memory_map(struct dma_buf_attachment *a, enum dma_data_direction d)
{
	return ERR_PTR(-EOPNOTSUPP);
}

static void memory_unmap(struct dma_buf_attachment *a, struct sg_table *t, enum dma_data_direction d) { }

static void memory_release(struct dma_buf *b)
{
	struct memory *m = b->priv;

	atomic_long_sub(m->size, &memory_used);
	vfree(m->data);
	kfree(m);
}

static int memory_mmap(struct dma_buf *b, struct vm_area_struct *vma)
{
	struct memory *m = b->priv;

	vma->vm_page_prot = pgprot_writecombine(vma->vm_page_prot);
	return remap_vmalloc_range(vma, m->data, vma->vm_pgoff);
}

static const struct dma_buf_ops memory_ops = {
	.map_dma_buf = memory_map, .unmap_dma_buf = memory_unmap,
	.release = memory_release, .mmap = memory_mmap,
};

static int ion_open(struct inode *i, struct file *f)
{
	struct idr *handles = kzalloc(sizeof(*handles), GFP_KERNEL);

	if (!handles)
		return -ENOMEM;
	idr_init_base(handles, 1);
	f->private_data = handles;
	return 0;
}

static int ion_release(struct inode *i, struct file *f)
{
	struct idr *handles = f->private_data;
	struct dma_buf *b;
	int id;

	idr_for_each_entry(handles, b, id)
		dma_buf_put(b);
	idr_destroy(handles);
	kfree(handles);
	return 0;
}

static long ion_ioctl(struct file *f, unsigned int cmd, unsigned long arg)
{
	struct idr *handles = f->private_data;

	if (cmd == 0xc0204900) {
		DEFINE_DMA_BUF_EXPORT_INFO(info);
		struct ion_new new;
		struct memory *m;
		struct dma_buf *b;

		if (copy_from_user(&new, (void __user *)arg, sizeof(new)))
			return -EFAULT;
		if (!new.size || new.size > SZ_64M)
			return -EINVAL;
		if (!(new.heaps & 0x11))	/* the dash has heap 0, system, and heap 4, CMA */
			return -ENODEV;
		m = kzalloc(sizeof(*m), GFP_KERNEL);
		if (!m)
			return -ENOMEM;
		m->size = PAGE_ALIGN(new.size);
		m->data = vmalloc_user(m->size);
		if (!m->data) {
			kfree(m);
			return -ENOMEM;
		}
		info.ops = &memory_ops;
		info.size = m->size;
		info.flags = O_RDWR;
		info.priv = m;
		b = dma_buf_export(&info);
		if (IS_ERR(b)) {
			vfree(m->data);
			kfree(m);
			return PTR_ERR(b);
		}
		atomic_long_add(m->size, &memory_used);
		new.handle = idr_alloc(handles, b, 1, 0, GFP_KERNEL);
		return copy_to_user((void __user *)arg, &new, sizeof(new)) ? -EFAULT : 0;
	}
	if (cmd == 0xc0084902 || cmd == 0xc0084904) {
		struct ion_file file;
		struct dma_buf *b;

		if (copy_from_user(&file, (void __user *)arg, sizeof(file)))
			return -EFAULT;
		b = idr_find(handles, file.handle);
		if (!b)
			return -EINVAL;
		get_dma_buf(b);
		file.fd = dma_buf_fd(b, O_CLOEXEC);
		return copy_to_user((void __user *)arg, &file, sizeof(file)) ? -EFAULT : 0;
	}
	if (cmd == 0xc0044901) {
		s32 handle;
		struct dma_buf *b;

		if (copy_from_user(&handle, (void __user *)arg, sizeof(handle)))
			return -EFAULT;
		b = idr_remove(handles, handle);
		if (!b)
			return -EINVAL;
		dma_buf_put(b);
		return 0;
	}
	if (cmd == 5) {
		struct ion_range r;

		if (copy_from_user(&r, (void __user *)arg, sizeof(r)) || r.end <= r.start)
			return -EFAULT;
		atomic_long_add(r.end - r.start, &flushed);
		return 0;
	}
	return -ENOTTY;
}

static const struct file_operations ion_fops = {
	.owner = THIS_MODULE, .open = ion_open, .release = ion_release, .unlocked_ioctl = ion_ioctl,
};
static struct miscdevice ion_device = {
	.minor = MISC_DYNAMIC_MINOR, .name = "ion", .fops = &ion_fops, .mode = 0666,
};

/* ---- /dev/disp ---- */

enum { CHANNELS = 4, LAYERS = 4, LAST_RGB = 0x17, REFRESH_MS = 17 };

struct layer {
	u32 mode;
	u8 zorder, alpha_mode, alpha_value, pad0;
	s32 win[4];
	u32 b_trd, trd_mode;
	s32 fd;
	u32 size[3][2], align[3], format, color_space, right_fd, pre_multiply;
	s64 crop[4];
	u32 flags, scan;
	u8 other[0x2c];
	s32 metadata_fd;
	u8 other2[0x20];
	u8 enable, pad1[3];
	u32 channel, layer, pad2;
};
static_assert(sizeof(struct layer) == 0xe0);

struct shown { struct layer set; struct dma_buf *buffer; u64 sum; };
struct leaving { struct delayed_work work; struct dma_buf *buffer; u64 sum; };
static struct shown shown[CHANNELS][LAYERS];
static DEFINE_MUTEX(display);
static bool refuse;
static char errors[4096];
static unsigned int errors_used, sets, gets, dashboard_gets;
static struct workqueue_struct *refresh;

static void complain(const char *format, ...)
{
	va_list list;

	va_start(list, format);
	errors_used += vscnprintf(errors + errors_used, sizeof(errors) - errors_used, format, list);
	va_end(list);
}

static u64 sum_of(struct dma_buf *b)
{
	const struct memory *m = b->priv;
	const u64 *p = m->data, *end = m->data + m->size;
	u64 sum = 0;

	for (; p < end; p += 31)
		sum = sum * 31 + READ_ONCE(*p);
	return sum;
}

/* The display may still be reading a picture until the refresh after it got another. */
static void left(struct work_struct *work)
{
	struct leaving *l = container_of(to_delayed_work(work), struct leaving, work);

	if (sum_of(l->buffer) != l->sum) {
		mutex_lock(&display);
		complain("a picture was changed while it was shown\n");
		mutex_unlock(&display);
	}
	dma_buf_put(l->buffer);
	kfree(l);
}

static void leave(struct shown *s)
{
	struct leaving *l = s->buffer ? kzalloc(sizeof(*l), GFP_KERNEL) : NULL;

	if (l) {
		INIT_DELAYED_WORK(&l->work, left);
		l->buffer = s->buffer;
		l->sum = s->sum;
		queue_delayed_work(refresh, &l->work, msecs_to_jiffies(REFRESH_MS));
	}
	s->buffer = NULL;
}

static void set(const struct layer *l)
{
	struct shown *s;
	struct dma_buf *b = NULL;

	++sets;
	if (l->channel >= CHANNELS || l->layer >= LAYERS) {
		complain("layer %u.%u was set and does not exist\n", l->channel, l->layer);
		return;
	}
	s = &shown[l->channel][l->layer];
	s->set = *l;
	if (l->enable && !l->mode) {
		b = refuse ? ERR_PTR(-EINVAL) : dma_buf_get(l->fd);
		if (IS_ERR(b)) {
			b = NULL;
			s->set.enable = 0;
		} else if (b->ops != &memory_ops) {
			complain("layer %u.%u was given memory the display cannot read\n", l->channel, l->layer);
			dma_buf_put(b);
			b = NULL;
			s->set.enable = 0;
		}
	}
	if (s->set.enable && l->channel && l->format > LAST_RGB)
		complain("layer %u.%u takes RGB only and got format 0x%x\n", l->channel, l->layer, l->format);
	if (b && l->format <= LAST_RGB && (u64)l->size[0][0] * l->size[0][1] * 4 > b->size)
		complain("layer %u.%u is larger than its memory\n", l->channel, l->layer);
	leave(s);
	s->buffer = b;
	if (b)
		s->sum = sum_of(b);
}

static long disp_ioctl(struct file *f, unsigned int cmd, unsigned long arg)
{
	unsigned long a[4];
	struct layer *l;
	unsigned long i;
	long rc = 0;

	if (copy_from_user(a, (void __user *)arg, sizeof(a)))
		return -EFAULT;
	if (cmd == 7)
		return 1280;
	if (cmd == 8)
		return 720;
	if (cmd == 0x48) {	/* the older request: only what is needed of it */
		u32 old[0xb8 / 4], c, n;

		if (a[0] || a[2] != 1 || copy_from_user(old, (void __user *)a[1], sizeof(old)))
			return -EFAULT;
		c = old[0xac / 4];
		n = old[0xb0 / 4];
		if (c >= CHANNELS || n >= LAYERS)
			return 0;
		mutex_lock(&display);
		memset(old, 0, sizeof(old));
		memcpy(old, &shown[c][n].set, 0x18);
		old[0x5c / 4] = shown[c][n].set.format;
		old[0x60 / 4] = shown[c][n].set.color_space;
		old[0xa8 / 4] = shown[c][n].set.enable;
		old[0xac / 4] = c;
		old[0xb0 / 4] = n;
		mutex_unlock(&display);
		return copy_to_user((void __user *)a[1], old, sizeof(old)) ? -EFAULT : 0;
	}
	if (cmd != 0x49 && cmd != 0x4a)
		return 0;
	if (a[0] || !a[2] || a[2] > CHANNELS * LAYERS)
		return -EFAULT;
	l = memdup_user((void __user *)a[1], a[2] * sizeof(*l));
	if (IS_ERR(l))
		return PTR_ERR(l);
	mutex_lock(&display);
	for (i = 0; i < a[2]; ++i) {
		if (cmd == 0x49)
			set(&l[i]);
		else if (l[i].channel < CHANNELS && l[i].layer < LAYERS) {
			const u32 channel = l[i].channel, layer = l[i].layer;

			++gets;
			dashboard_gets += channel < 2;

			l[i] = shown[channel][layer].set;
			l[i].channel = channel;
			l[i].layer = layer;
		}
	}
	mutex_unlock(&display);
	if (cmd == 0x4a && copy_to_user((void __user *)a[1], l, a[2] * sizeof(*l)))
		rc = -EFAULT;
	kfree(l);
	return rc;
}

static const struct file_operations disp_fops = { .owner = THIS_MODULE, .unlocked_ioctl = disp_ioctl };
static struct miscdevice disp_device = {
	.minor = MISC_DYNAMIC_MINOR, .name = "disp", .fops = &disp_fops, .mode = 0666,
};

/* ---- /dev/fb0 ---- */

/* The memory of the Launcher's own picture: it shows one half and draws in the other. What a test
 * writes here does not reach a layer; the dashboard in /proc/dash368 is one of its own. The machine
 * may have an fb0 too, so only the dash's /dev gives it that name. */
/* 1: the screen of a 368K, 1024 x 600. Read when the page is asked about. */
static bool small;
module_param(small, bool, 0644);

enum { PAGE_WIDTH = 1280, PAGE_HEIGHT = 720, PAGE_LINE = PAGE_WIDTH * 4, PAGE_BYTES = PAGE_LINE * PAGE_HEIGHT * 2 };
static void *page_memory;
static struct fb_var_screeninfo page_view = {
	.xres = PAGE_WIDTH, .yres = PAGE_HEIGHT, .xres_virtual = PAGE_WIDTH, .yres_virtual = PAGE_HEIGHT * 2,
	.bits_per_pixel = 32, .blue = { 0, 8 }, .green = { 8, 8 }, .red = { 16, 8 }, .transp = { 24, 8 },
};

static long page_ioctl(struct file *f, unsigned int cmd, unsigned long arg)
{
	const struct fb_fix_screeninfo fix = { .smem_len = small ? 1024 * 4 * 600 * 2 : PAGE_BYTES, .line_length = small ? 1024 * 4 : PAGE_LINE };
	struct fb_var_screeninfo v;

	page_view.xres = page_view.xres_virtual = small ? 1024 : PAGE_WIDTH;
	page_view.yres = small ? 600 : PAGE_HEIGHT;
	page_view.yres_virtual = page_view.yres * 2;

	if (cmd == FBIOGET_FSCREENINFO)
		return copy_to_user((void __user *)arg, &fix, sizeof(fix)) ? -EFAULT : 0;
	if (cmd == FBIOGET_VSCREENINFO)
		return copy_to_user((void __user *)arg, &page_view, sizeof(page_view)) ? -EFAULT : 0;
	if (cmd != FBIOPAN_DISPLAY)
		return -ENOTTY;
	if (copy_from_user(&v, (void __user *)arg, sizeof(v)))
		return -EFAULT;
	if (v.yoffset > PAGE_HEIGHT)
		return -EINVAL;
	WRITE_ONCE(page_view.yoffset, v.yoffset);
	return 0;
}

static int page_mmap(struct file *f, struct vm_area_struct *vma)
{
	vma->vm_page_prot = pgprot_writecombine(vma->vm_page_prot);
	return remap_vmalloc_range(vma, page_memory, vma->vm_pgoff);
}

static const struct file_operations page_fops = {
	.owner = THIS_MODULE, .unlocked_ioctl = page_ioctl, .mmap = page_mmap,
};
static struct miscdevice page_device = {
	.minor = MISC_DYNAMIC_MINOR, .name = "dash368-fb0", .fops = &page_fops, .mode = 0666,
};

/* ---- /proc/dash368 ---- */

static int layers_show(struct seq_file *q, void *v)
{
	unsigned int c, n;

	mutex_lock(&display);
	for (c = 0; c < CHANNELS; ++c)
		for (n = 0; n < LAYERS; ++n) {
			const struct layer *l = &shown[c][n].set;

			if (l->enable)
				seq_printf(q, "%u.%u z %u alpha %u/%u at %d,%d %dx%d size %ux%u crop %lld,%lld %lldx%lld format 0x%x space 0x%x\n",
					   c, n, l->zorder, l->alpha_mode, l->alpha_value, l->win[0], l->win[1],
					   l->win[2], l->win[3], l->size[0][0], l->size[0][1], l->crop[0] >> 32,
					   l->crop[1] >> 32, l->crop[2] >> 32, l->crop[3] >> 32, l->format, l->color_space);
		}
	mutex_unlock(&display);
	return 0;
}

static int errors_show(struct seq_file *q, void *v)
{
	mutex_lock(&display);
	seq_write(q, errors, errors_used);
	mutex_unlock(&display);
	return 0;
}

static ssize_t errors_clear(struct file *f, const char __user *p, size_t n, loff_t *o)
{
	mutex_lock(&display);
	errors_used = 0;
	mutex_unlock(&display);
	return n;
}

static int errors_open(struct inode *i, struct file *f) { return single_open(f, errors_show, NULL); }

static int numbers_show(struct seq_file *q, void *v)
{
	seq_printf(q, "memory %ld\nflushed %ld\nsets %u\ngets %u\ndashboard_gets %u\n", atomic_long_read(&memory_used),
		   atomic_long_read(&flushed), sets, gets, dashboard_gets);
	return 0;
}

static ssize_t refuse_write(struct file *f, const char __user *p, size_t n, loff_t *o)
{
	char c;

	if (!n || get_user(c, p))
		return -EFAULT;
	refuse = c == '1';
	return n;
}

static ssize_t picture_read(struct file *f, char __user *p, size_t n, loff_t *o)
{
	const struct shown *s = pde_data(file_inode(f));
	ssize_t rc = 0;

	mutex_lock(&display);
	if (s->set.enable && s->buffer) {
		const struct memory *m = s->buffer->priv;

		rc = simple_read_from_buffer(p, n, o, m->data, m->size);
	}
	mutex_unlock(&display);
	return rc;
}

static const struct proc_ops picture_ops = { .proc_read = picture_read };
static const struct proc_ops refuse_ops = { .proc_write = refuse_write };
static const struct proc_ops errors_ops = {
	.proc_open = errors_open, .proc_read = seq_read, .proc_lseek = seq_lseek,
	.proc_release = single_release, .proc_write = errors_clear,
};

/* ---- /sys/class/disp/disp/attr/sys ---- */

static bool nolist;
module_param(nolist, bool, 0644);
static struct class *disp_class;
static struct device *disp_shown;

static ssize_t sys_show(struct device *d, struct device_attribute *a, char *p)
{
	int c, n, at;

	if (nolist)
		return scnprintf(p, PAGE_SIZE, "nothing\n");
	at = scnprintf(p, PAGE_SIZE, "screen 0:\nde_rate 696000000 hz, ref_fps:60\n"
		       "mgr0: 1280x720 fmt[rgb] cs[0x204] range[full] eotf[0x4] bits[8bits] err[4] force_sync[4] unblank direct_show[false]\n"
		       "dmabuf: cache[8] cache max[14] umap skip[384] overflow[1029]\n");
	mutex_lock(&display);
	for (c = 0; c < CHANNELS; ++c)
		for (n = 0; n < LAYERS; ++n) {
			const struct layer *l = &shown[c][n].set;

			if (l->enable)
				at += scnprintf(p + at, PAGE_SIZE - at,
					"   BUF    enable ch[%d] lyr[%d] z[%d] prem[N] a[%s %3d] fmt[%3u] fb[%4u,%4u;%4u,%4u;%4u,%4u] crop[%4u,%4u,%4u,%4u] frame[%4d,%4d,%4d,%4d] addr[%8x,%8x,%8x] flags[0x%8x] trd[0,0]\ndepth[ 0] transf[0]\n",
					c, n, l->zorder, l->alpha_mode ? "globl" : "pixel", l->alpha_value, l->format,
					l->size[0][0], l->size[0][1], 0, 0, 0, 0, (u32)(l->crop[0] >> 32), (u32)(l->crop[1] >> 32),
					(u32)(l->crop[2] >> 32), (u32)(l->crop[3] >> 32), l->win[0], l->win[1], l->win[2], l->win[3], 0, 0, 0, 0);
		}
	mutex_unlock(&display);
	return at + scnprintf(p + at, PAGE_SIZE - at, "screen 1:\nde_rate 696000000 hz, ref_fps:60\n");
}
static DEVICE_ATTR(sys, 0444, sys_show, NULL);
static struct attribute *disp_attributes[] = { &dev_attr_sys.attr, NULL };
static const struct attribute_group disp_group = { .name = "attr", .attrs = disp_attributes };
static const struct attribute_group *disp_groups[] = { &disp_group, NULL };

static int __init dash_init(void)
{
	struct proc_dir_entry *dir;
	unsigned int c, n;
	int rc;

	refresh = alloc_workqueue("dash368", 0, 0);
	if (!refresh)
		return -ENOMEM;
	rc = misc_register(&ion_device);
	if (rc)
		goto queue;
	rc = misc_register(&disp_device);
	if (rc)
		goto ion;
	page_memory = vmalloc_user(PAGE_BYTES);
	rc = page_memory ? misc_register(&page_device) : -ENOMEM;
	if (rc)
		goto disp;
	disp_class = class_create(THIS_MODULE, "disp");
	if (IS_ERR(disp_class)) {
		rc = PTR_ERR(disp_class);
		misc_deregister(&page_device);
		goto disp;
	}
	disp_shown = device_create_with_groups(disp_class, NULL, MKDEV(0, 0), NULL, disp_groups, "disp");
	if (IS_ERR(disp_shown)) {
		rc = PTR_ERR(disp_shown);
		class_destroy(disp_class);
		misc_deregister(&page_device);
		goto disp;
	}
	dir = proc_mkdir("dash368", NULL);
	proc_create_single("layers", 0444, dir, layers_show);
	proc_create_single("numbers", 0444, dir, numbers_show);
	proc_create("errors", 0644, dir, &errors_ops);
	proc_create("refuse", 0200, dir, &refuse_ops);
	for (c = 0; c < CHANNELS; ++c)
		for (n = 0; n < LAYERS; ++n) {
			char name[4] = { '0' + c, '.', '0' + n, 0 };

			proc_create_data(name, 0444, dir, &picture_ops, &shown[c][n]);
		}
	return 0;
disp:
	vfree(page_memory);
	misc_deregister(&disp_device);
ion:
	misc_deregister(&ion_device);
queue:
	destroy_workqueue(refresh);
	return rc;
}

static void __exit dash_exit(void)
{
	unsigned int c, n;

	device_unregister(disp_shown);
	class_destroy(disp_class);
	remove_proc_subtree("dash368", NULL);
	misc_deregister(&page_device);
	vfree(page_memory);
	misc_deregister(&disp_device);
	for (c = 0; c < CHANNELS; ++c)
		for (n = 0; n < LAYERS; ++n)
			leave(&shown[c][n]);
	msleep(2 * REFRESH_MS);
	flush_workqueue(refresh);
	destroy_workqueue(refresh);
	misc_deregister(&ion_device);
}

module_init(dash_init);
module_exit(dash_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Stand-in for the display and picture memory of a ZONTES 368G");
MODULE_IMPORT_NS(DMA_BUF);
