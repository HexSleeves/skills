# Bind-mounting host filesystems in a throwaway harness

Read this before running `mount --rbind` on an API filesystem (`/dev`, `/sys`, `/run`) into a chroot or repair root. A recursive bind copies shared propagation, so unmounting the copy can unmount the original.

**Setup:** right after the `mount --rbind`, and before using the harness, run `mount --make-rprivate <target>`.

**Teardown:**

1. Assert that `findmnt -o PROPAGATION <target>` reads `private`. If it does not, refuse the recursive unmount.
2. Unmount.
3. Confirm that host sentinel mounts such as `/dev/pts` and `/sys/fs/cgroup` still exist.
