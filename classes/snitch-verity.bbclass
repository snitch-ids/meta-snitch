# dm-verity root hash for snitch-initramfs (conf/distro/include/snitch-verity.inc).
#
# meta-security's dm-verity-img writes the root hash (dm-verity.env) to
# STAGING_VERITY_DIR each time it makes DM_VERITY_IMAGE's .verity file. That
# can happen without the file being deployed (rm_work, sstate), so the
# hash there doesn't always belong to the deployed image. This class
# deploys the env file next to the image, in the same task (and sstate
# object), and snitch-initramfs takes it from there.

# The deployed env file (a link to the one with the image's name).
SNITCH_VERITY_ENV = "${DM_VERITY_IMAGE}${IMAGE_MACHINE_SUFFIX}.${DM_VERITY_IMAGE_TYPE}.verity.env"

IMAGE_POSTPROCESS_COMMAND:append = "${@' snitch_verity_deploy_env' if d.getVar('DM_VERITY_IMAGE') and d.getVar('PN').endswith(d.getVar('DM_VERITY_IMAGE')) else ''}"

snitch_verity_deploy_env() {
	env=${IMAGE_NAME}.${DM_VERITY_IMAGE_TYPE}.verity.env
	install -m 0644 ${STAGING_VERITY_DIR}/${DM_VERITY_IMAGE}.${DM_VERITY_IMAGE_TYPE}.verity.env ${IMGDEPLOYDIR}/$env
	ln -sf $env ${IMGDEPLOYDIR}/${SNITCH_VERITY_ENV}
}
