#ifndef CONV1_IOCTL_H
#define CONV1_IOCTL_H
#include <linux/types.h>
#include <linux/ioctl.h>
struct conv1_info {
    __u32 hw_id, status, cycle_count, error_code;
};
#define CONV1_MAGIC 'C'
#define CONV1_GET_INFO _IOR(CONV1_MAGIC, 0, struct conv1_info)
#define CONV1_RUN _IOR(CONV1_MAGIC, 1, struct conv1_info)
#endif
