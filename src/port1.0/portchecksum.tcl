# -*- coding: utf-8; mode: tcl; tab-width: 4; indent-tabs-mode: nil; c-basic-offset: 4 -*- vim:fenc=utf-8:ft=tcl:et:sw=4:ts=4:sts=4

# License: see portchecksum_run.tcl

package provide portchecksum 1.0

set org.macports.checksum [target_new org.macports.checksum portchecksum::checksum_main]
target_provides ${org.macports.checksum} checksum
target_requires ${org.macports.checksum} main fetch
target_prerun ${org.macports.checksum} portchecksum::checksum_start
target_runpkg ${org.macports.checksum} portchecksum_run

namespace eval portchecksum {

    # The list of the types of checksums we know.
    variable checksum_types [list md5 sha1 rmd160 sha256 blake3 size]

    # types to recommend if none are specified in the portfile
    variable default_checksum_types [list rmd160 sha256 size]

    # types that are considered secure
    variable secure_checksum_types [list rmd160 sha256 blake3]

    # types that portlint recommends a Portfile include (unless it already
    # uses blake3, which is secure on its own)
    variable recommended_checksum_types [list rmd160 sha256]
}

# Options
options checksums checksum.skip

# Defaults
default checksums {}
default checksum.skip false

# Tracing for port bump
if {[info exists user_options(trace_checksums)]} {
    proc portchecksum::trace_checksums {name1 name2 op} {
        variable checksum_set_lines
        # get call site(s) in the Portfile
        for {set level [info frame]} {$level > 0} {incr level -1} {
            set framedict [info frame $level]
            if {![dict exists $framedict file] || [file tail [dict get $framedict file]] ne "Portfile"} {
                continue
            }
            if {[dict exists $framedict line]} {
                # convert to 0 indexed
                lappend checksum_set_lines [expr {[dict get $framedict line]-1}]
            }
        }
    }
    trace add variable checksums write portchecksum::trace_checksums
}
