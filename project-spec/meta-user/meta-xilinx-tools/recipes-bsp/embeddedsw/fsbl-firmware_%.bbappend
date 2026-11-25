do_configure:append:zynq() {
    init_source="${B}/${XSCTH_PROJ}/ps7_init.c"
    [ -f "$init_source" ] || bbfatal "Zynq FSBL PS7 initialization source is missing: $init_source"

    sed -i \
        -e '/EMIT_MASKWRITE(0xF8006014,/Is/0x00040EDB/0x0004159B/I' \
        -e '/EMIT_MASKWRITE(0xF8006018,/Is/0x44E444D3/0x44E458D3/I' \
        -e '/EMIT_MASKWRITE(0xF8006020,/Is/0x270872B0/0x270872D0/I' \
        -e '/EMIT_MASKWRITE(0xF8006020,/Is/0x272872B0/0x272872D0/I' \
        "$init_source"

    [ "$(sed -n '/EMIT_MASKWRITE(0xF8006014,.*0x0004159B/Ip' "$init_source" | wc -l)" -eq 3 ] &&
        [ "$(sed -n '/EMIT_MASKWRITE(0xF8006018,.*0x44E458D3/Ip' "$init_source" | wc -l)" -eq 3 ] &&
        [ "$(sed -n '/EMIT_MASKWRITE(0xF8006020,.*0x270872D0/Ip' "$init_source" | wc -l)" -eq 1 ] &&
        [ "$(sed -n '/EMIT_MASKWRITE(0xF8006020,.*0x272872D0/Ip' "$init_source" | wc -l)" -eq 2 ] ||
        bbfatal "Unexpected Zynq FSBL DDR timing table in $init_source"
}
