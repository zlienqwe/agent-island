#include <libproc.h>
#include <zstd.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

static inline int codexTerminal(pid_t pid, struct proc_bsdinfo *info, char *tty, int length) {
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, info, sizeof(*info)) != sizeof(*info)
        || strcmp(info->pbi_comm, "codex") != 0 || info->e_tdev == (uint32_t)-1) return 0;
    struct vnode_fdinfowithpath node;
    if (proc_pidfdinfo(pid, 0, PROC_PIDFDVNODEPATHINFO, &node, sizeof(node)) == sizeof(node)
        && strncmp(node.pvip.vip_path, "/dev/tty", 8) == 0) {
        return strlcpy(tty, node.pvip.vip_path + 5, length) < (size_t)length;
    }
    return devname_r((dev_t)info->e_tdev, S_IFCHR, tty, length) != NULL;
}

static inline int codexDirectory(pid_t pid, char *directory, size_t length) {
    struct proc_vnodepathinfo paths;
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, sizeof(paths)) != sizeof(paths)) return 0;
    return strlcpy(directory, paths.pvi_cdir.vip_path, length) < length;
}
