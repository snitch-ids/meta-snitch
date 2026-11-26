# snitch on a dm-verity root file system. Needs meta-security
# (dm-verity-img.bbclass, initramfs-module-dmverity). After snitch.inc:
#
#   require conf/distro/include/snitch.inc
#   require conf/distro/include/snitch-verity.inc
#   DM_VERITY_IMAGE = "my-image"
#
# The build appends a hash tree to the image's root file system
# (my-image-MACHINE.rootfs.ext4.verity, the root device: root=/dev/...).
# snitch's initramfs (bundled into the kernel) opens it with the root hash
# from the build and mounts it read-only, then loads snitch's BPF programs.
# Sign the kernel image (secure boot, a FIT image) to make the root hash
# trustworthy: nothing else checks it.
#
# snitch notices the verified root by itself: it doesn't hash the files on
# it, sends the root hash with its heartbeats, and reports programs and
# libraries from anywhere else (report_unknown_code).

IMAGE_CLASSES += "dm-verity-img snitch-verity"
DM_VERITY_IMAGE_TYPE ?= "ext4"

# The kernel options come from snitch-kernel.bbclass, for any kernel;
# meta-security's "security" distro feature only adds them to linux-yocto.
SKIP_META_SECURITY_SANITY_CHECK = "1"

# dm-verity mounts the root read-only anyway; the image feature fits the
# image to that: /var/lib and the like become overlays over the image's
# content (volatile-binds), so snitch's hash database from the build stays
# usable (and is back to the build's at every boot). If /etc keeps changes
# (overlayfs-etc), keep /var/lib's too (VOLATILE_BINDS, as in
# kas/verity-data.yml), or accepted changes are reported again after a reboot.
IMAGE_FEATURES:append:pn-${DM_VERITY_IMAGE} = " read-only-rootfs"
