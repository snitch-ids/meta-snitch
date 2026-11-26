# Hash snitch's watched files when the image is built.
#
# snitch's baseline (its hash database) is then what the build produced,
# not what the device holds at its first boot, which may already be
# tampered with. snitch-init.service doesn't run on such an image, and
# snitch.service compares the files with the baseline whenever it starts.
#
# Usage: inherit snitch-baseline (in the image recipe), or
#   IMAGE_CLASSES += "snitch-baseline"

# Files the first boot rewrites (systemd writes the machine id, and
# ldconfig.service the library cache). snitch-firstboot.service accepts
# their new content once, before snitch.service starts.
SNITCH_BASELINE_ACCEPT ?= "${sysconfdir}/machine-id ${sysconfdir}/ld.so.cache"

do_image[depends] += "snitch-native:do_populate_sysroot"
# Runs last among the commands that change file content
# (reproducible_final_image_task, appended later, only sets times).
IMAGE_PREPROCESS_COMMAND += "snitch_baseline"

snitch_baseline () {
	config=${IMAGE_ROOTFS}${sysconfdir}/snitch/config.yaml
	if [ ! -f $config ]; then
		bbnote "snitch-baseline: snitch is not in the image"
		return
	fi
	snitch --init --root ${IMAGE_ROOTFS} --config $config
	root=$(sed -n 's/^snitch_root: *//p' $config)
	[ -n "$root" ] || bbfatal "snitch-baseline: no snitch_root in $config"
	[ -d ${IMAGE_ROOTFS}$root/db ] || bbfatal "snitch-baseline: no database in $root"
	echo "SNITCH_ACCEPT=${SNITCH_BASELINE_ACCEPT}" > ${IMAGE_ROOTFS}$root/accept-at-first-boot
}

# overlayfs-etc mounts /etc with xino=off. Files from the image and from the
# data partition can then have the same inode number, and snitch's BPF
# programs, which know files by device and inode number, can't tell them
# apart (snitch warns about it). With xino=on, overlayfs makes the numbers
# unique; it needs layers with 32-bit inode numbers, like ext4.
ROOTFS_POSTPROCESS_COMMAND:append = "${@bb.utils.contains('IMAGE_FEATURES', 'overlayfs-etc', ' snitch_overlayfs_etc_xino', '', d)}"

snitch_overlayfs_etc_xino () {
	# The generated script is /sbin/init or /sbin/preinit
	# (OVERLAYFS_ETC_USE_ORIG_INIT_NAME); the other one is init itself.
	for f in ${IMAGE_ROOTFS}${base_sbindir}/init ${IMAGE_ROOTFS}${base_sbindir}/preinit; do
		[ -f $f ] && [ ! -L $f ] && grep -q 'xino=off' $f || continue
		sed -i 's/xino=off/xino=on/' $f
		bbnote "snitch-baseline: $f mounts /etc with xino=on"
	done
}
