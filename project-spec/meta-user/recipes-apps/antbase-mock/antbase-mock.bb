SUMMARY = "Antbase simulated stereo TCP service"
LICENSE = "CLOSED"

FILESEXTRAPATHS:prepend := "${THISDIR}/../../../../ps_app:"
SRC_URI = "file://Makefile file://src file://antbase-mock.init file://antbase-mock.default"

S = "${WORKDIR}"

inherit update-rc.d

INITSCRIPT_NAME = "antbase-mock"
INITSCRIPT_PARAMS = "start 90 2 3 4 5 . stop 10 0 1 6 ."

do_compile() {
    oe_runmake
}

do_install() {
    install -d ${D}${bindir} ${D}${sysconfdir}/init.d ${D}${sysconfdir}/default
    install -m 0755 antbase-server ${D}${bindir}/antbase-server
    install -m 0755 ${WORKDIR}/antbase-mock.init ${D}${sysconfdir}/init.d/antbase-mock
    install -m 0644 ${WORKDIR}/antbase-mock.default ${D}${sysconfdir}/default/antbase-mock
}

CONFFILES:${PN} += "${sysconfdir}/default/antbase-mock"
