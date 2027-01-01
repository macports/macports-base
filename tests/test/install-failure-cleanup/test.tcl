package require tcltest 2
namespace import tcltest::*

source [file dirname $argv0]/../library.tcl

makeFile "" $output_file
makeDirectory $work_dir
set path [file dirname [file normalize $argv0]]

load_variables $path
set_dir
set fd [open ${test_root}/macports.conf a]
puts $fd "portimage_mode directory"
close $fd
port_index

set software ${test_root}/opt/local/var/macports/software/installfailurecleanup

# Run port with the given arguments; return its output.
proc port_output {args} {
    global portsrc test_tclsh top_srcdir
    catch {
        without_darwintrace_env {
            with_portsrc $portsrc {
                exec -ignorestderr ${test_tclsh} ${top_srcdir}/src/port/port.tcl {*}$args 2>@1
            }
        }
    } out
    return $out
}

proc install_variant {variant} {
    global path
    port_clean $path
    return [port_output install installfailurecleanup +$variant]
}

proc registered {variant} {
    return [string match "*+$variant*" [port_output -q installed installfailurecleanup]]
}

proc images {variant} {
    global software
    return [llength [glob -nocomplain -directory $software *+$variant*]]
}

# Registration creates a directory under registry/portfiles; a regular
# file in its place makes it fail.
set registry ${test_root}/opt/local/var/macports/registry
file mkdir $registry
close [open ${registry}/portfiles w]

set install_failed [port_install installfailurecleanup]

test install_fails {
    The install fails while registering the port.
} -body {
    list $install_failed [expr {[get_line $path/$output_file "*Failed to install installfailurecleanup*portfiles*"] ne "-1"}]
} -result {1 1}

test image_removed {
    No image directory is left for the port that failed to install.
} -body {
    glob -nocomplain -directory $software *
} -result {}

file delete ${registry}/portfiles

set out_after [install_variant sigint_after]

test sigint_after_keeps_image {
    An install interrupted just after registering is aborted, the port stays
    registered, and its image is kept.
} -body {
    list [string match "*Aborted: SIGINT*" $out_after] [registered sigint_after] [images sigint_after]
} -result {1 1 1}

set out_before [install_variant sigint_before]

test sigint_before_cleans_up {
    An install interrupted once its image is written, while another variant
    is registered, is aborted, the variant is not registered, its image is
    removed, and the registered variant's image is kept.
} -body {
    list [string match "*Aborted: SIGINT*" $out_before] [registered sigint_before] \
        [images sigint_before] [images sigint_after]
} -result {1 0 0 1}

test leftover_replaced {
    An install over a leftover image directory succeeds, and the stale files
    are not part of the new image.
} -setup {
    # An image directory with no registry entry, for the port without
    # variants.
    set leftover [string map {+sigint_after {}} [glob -directory $software *+sigint_after*]]
    file mkdir $leftover
    close [open ${leftover}/STALE w]
    port_clean $path
} -body {
    list [port_install installfailurecleanup] [file isdirectory $leftover] [file exists ${leftover}/STALE]
} -result {0 1 0}

cleanup
cleanupTests
