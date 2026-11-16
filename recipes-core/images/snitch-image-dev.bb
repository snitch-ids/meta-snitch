SUMMARY = "Development image for snitch eBPF work (root login without password, ssh, bpftool)"
LICENSE = "MIT"

inherit core-image

IMAGE_FEATURES += "ssh-server-dropbear empty-root-password allow-empty-password allow-root-login"

IMAGE_INSTALL += "\
    packagegroup-core-boot \
    bpftool \
    snitch \
    ${CORE_IMAGE_EXTRA_INSTALL} \
"
