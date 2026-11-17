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
