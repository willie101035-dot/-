#include <linux/module.h>
#include <linux/fs.h>
#include <linux/io.h>
#include <linux/ioport.h>
#include <linux/miscdevice.h>
#include <linux/uaccess.h>
#include <linux/mutex.h>
#include <linux/iopoll.h>
#include "conv1_ioctl.h"

#define REG_BASE 0x60040000
#define REG_SIZE 0x1000
#define CONTROL 0x00
#define STATUS 0x04
#define INPUT_ADDR 0x08
#define WEIGHT_ADDR 0x10
#define OUTPUT_ADDR 0x18
#define CYCLE_COUNT 0x20
#define ERROR_CODE 0x28
#define HW_ID 0x2C
#define INPUT_DDR 0xC8000000
#define WEIGHT_DDR 0xC8040000
#define OUTPUT_DDR 0xC8080000
#define EXPECTED_ID 0x08147001
#define BUSY_BIT BIT(0)
#define DONE_BIT BIT(1)
#define ERROR_BIT BIT(2)

static void __iomem *regs;
static DEFINE_MUTEX(conv1_lock);
static void conv1_get_info(struct conv1_info *info)
{
    info->hw_id = readl(regs + HW_ID);
    info->status = readl(regs + STATUS);
    info->cycle_count = readl(regs + CYCLE_COUNT);
    info->error_code = readl(regs + ERROR_CODE);
}

static int conv1_run(void)
{
    u32 status = readl(regs + STATUS);
    int ret;
    if (status & BUSY_BIT) return -EBUSY;
    if (status & ERROR_BIT) return -EIO;
    writel(2, regs + CONTROL);
    ret = readl_poll_timeout(regs + STATUS, status,
                            !(status & DONE_BIT), 100, 100000);
    if (ret) return ret;
    writel(INPUT_DDR, regs + INPUT_ADDR);
    writel(WEIGHT_DDR, regs + WEIGHT_ADDR);
    writel(OUTPUT_DDR, regs + OUTPUT_ADDR);
    if (readl(regs + INPUT_ADDR) != INPUT_DDR ||
        readl(regs + WEIGHT_ADDR) != WEIGHT_DDR ||
        readl(regs + OUTPUT_ADDR) != OUTPUT_DDR)
        return -EIO;
    wmb();
    writel(1, regs + CONTROL);
    ret = readl_poll_timeout(regs + STATUS, status,
                            status & (DONE_BIT | ERROR_BIT),
                            1000, 120000000);
    if (ret) return ret;
    return (status & ERROR_BIT) ? -EIO : 0;
}

static long conv1_ioctl(struct file *file, unsigned int cmd,
                       unsigned long arg)
{
    struct conv1_info info;
    int ret;
    if (mutex_lock_interruptible(&conv1_lock)) return -ERESTARTSYS;
    switch (cmd) {
    case CONV1_GET_INFO: ret = 0; break;
    case CONV1_RUN: ret = conv1_run(); break;
    default: ret = -ENOTTY; goto out;
    }
    conv1_get_info(&info);
    if (copy_to_user((void __user *)arg, &info, sizeof(info)))
        ret = -EFAULT;
out:
    mutex_unlock(&conv1_lock);
    return ret;
}

static const struct file_operations conv1_fops = {
    .owner = THIS_MODULE,
    .unlocked_ioctl = conv1_ioctl,
    .llseek = no_llseek,
};
static struct miscdevice conv1_device = {
    .minor = MISC_DYNAMIC_MINOR,
    .name = "conv1", .fops = &conv1_fops, .mode = 0600,
};
static int __init conv1_init(void)
{
    int ret;
    if (!request_mem_region(REG_BASE, REG_SIZE, "conv1")) return -EBUSY;
    regs = ioremap(REG_BASE, REG_SIZE);
    if (!regs) { ret = -ENOMEM; goto release_region; }
    if (readl(regs + HW_ID) != EXPECTED_ID) {
        pr_err("conv1: invalid hardware ID\n");
        ret = -ENODEV;
        goto unmap;
    }
    ret = misc_register(&conv1_device);
    if (ret) goto unmap;
    pr_info("conv1: driver loaded, HW_ID = 0x%08x\n", readl(regs + HW_ID));
    return 0;
unmap:
    iounmap(regs);
release_region:
    release_mem_region(REG_BASE, REG_SIZE);
    return ret;
}
static void __exit conv1_exit(void)
{
    misc_deregister(&conv1_device);
    if (readl(regs + STATUS) & BUSY_BIT)
        pr_warn("conv1: accelerator still busy\n");
    iounmap(regs);
    release_mem_region(REG_BASE, REG_SIZE);
}
module_init(conv1_init);
module_exit(conv1_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("ResNet50 Conv1 FPGA Accelerator Driver");
MODULE_VERSION("1.0");
