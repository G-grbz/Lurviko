#pragma once
#include <sys/stat.h>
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
        const unsigned mask = minimal ? STATX_TYPE | STATX_SIZE
            : STATX_TYPE | STATX_MODE | STATX_SIZE | STATX_INO | STATX_MTIME | STATX_CTIME | STATX_NLINK;
        // Blocks are requested but optional: a filesystem that cannot report
        // them leaves st_blocks at 0, which directorySizeFileBytes() treats
        // as "unknown" and falls back to the logical size.
        if (::syscall(SYS_statx, fd, name, AT_SYMLINK_NOFOLLOW, mask | STATX_BLOCKS, &sx) == 0
                && (sx.stx_mask & mask) == mask) {
            *out = {};
            out->st_mode = sx.stx_mode; out->st_size = sx.stx_size; out->st_ino = sx.stx_ino;
            if (sx.stx_mask & STATX_NLINK) out->st_nlink = sx.stx_nlink;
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

// Bytes a regular file contributes to a folder's size. A sparse file (VM disk
// image, preallocated download) counts only its allocated data: its logical
// size can be terabytes on a small disk, and summing it made folders report
// many times their disk's capacity. Ordinary files keep their exact size.
// st_blocks == 0 means "not reported" (or no data at all) and also falls back.
inline long long directorySizeFileBytes(const struct stat& info)
{
    const long long allocated = static_cast<long long>(info.st_blocks) * 512;
    return info.st_blocks > 0 && allocated < info.st_size ? allocated : static_cast<long long>(info.st_size);
}
