#pragma once
#include <sys/stat.h>
#include <sys/statfs.h>
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#include <unistd.h>
#include <fcntl.h>

// Request only fields used by the caller, and verify mask coverage. No
// DONT_SYNC: disk-backed metadata is still allowed to require real I/O.
inline int directoryMetadataAt(int fd, const char* name, struct stat* out, bool minimal = false, bool useStatx = true)
{
#ifdef SYS_statx
    if (useStatx) {
        struct statx sx {};
        const unsigned mask = minimal ? STATX_TYPE | STATX_SIZE | STATX_INO | STATX_NLINK
            : STATX_TYPE | STATX_MODE | STATX_SIZE | STATX_INO | STATX_MTIME | STATX_CTIME | STATX_NLINK;
        // Blocks are requested but optional: a filesystem that cannot report
        // them leaves st_blocks at 0. See directorySizeDiskBytes().
        if (::syscall(SYS_statx, fd, name, AT_SYMLINK_NOFOLLOW, mask | STATX_BLOCKS, &sx) == 0
                && (sx.stx_mask & mask) == mask) {
            *out = {};
            out->st_mode = sx.stx_mode; out->st_size = sx.stx_size; out->st_ino = sx.stx_ino;
            out->st_nlink = sx.stx_nlink;
            if (sx.stx_mask & STATX_BLOCKS) out->st_blocks = static_cast<blkcnt_t>(sx.stx_blocks);
            out->st_dev = makedev(sx.stx_dev_major, sx.stx_dev_minor);
            out->st_mtim = {sx.stx_mtime.tv_sec, sx.stx_mtime.tv_nsec};
            out->st_ctim = {sx.stx_ctime.tv_sec, sx.stx_ctime.tv_nsec};
            return 0;
        }
    }
#endif
    return ::fstatat(fd, name, out, AT_SYMLINK_NOFOLLOW);
}

// Bytes an entry occupies on disk, counted the way `du` counts them: its
// allocated 512-byte blocks. Small files round up to whole blocks, sparse
// files (VM disk images, preallocated downloads) count only the data they
// hold, and a file that was created but never written counts nothing.
//
// trustZeroBlocks is false on filesystems where "0 blocks" for a non-empty
// regular file means "not reported" (see directorySizeReportsBlocks()); only
// there does the logical size stand in.
inline long long directorySizeDiskBytes(const struct stat& info, bool trustZeroBlocks = true)
{
    if (info.st_blocks == 0 && !trustZeroBlocks && S_ISREG(info.st_mode))
        return static_cast<long long>(info.st_size);
    return static_cast<long long>(info.st_blocks) * 512;
}

// Local filesystems report allocation exactly. FUSE and network filesystems
// pass on whatever their server or daemon says, and some say nothing at all;
// a folder of real files would then read as empty.
inline bool directorySizeReportsBlocks(long filesystemType)
{
    switch (static_cast<unsigned long>(filesystemType) & 0xffffffffUL) {
    case 0x65735546UL: // FUSE (sshfs, ntfs-3g, rclone, ...)
    case 0x00006969UL: // NFS
    case 0xff534d42UL: // CIFS
    case 0xfe534d42UL: // SMB2/3
    case 0x0000517bUL: // SMB
    case 0x01021997UL: // 9p
    case 0x00c36400UL: // Ceph
    case 0x5346414fUL: // AFS
    case 0x73757245UL: // Coda
        return false;
    default:
        return true;
    }
}
