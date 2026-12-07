package require tcltest 2
namespace import tcltest::*

source [file dirname $argv0]/../library.tcl

makeFile "" $output_file
makeDirectory $work_dir
set path [file dirname [file normalize $argv0]]

load_variables $path
set_dir
port_index

set fixtures ${test_root}/fixtures
file mkdir $fixtures

# Runs port with the given arguments from the fixtures directory, with
# its output replacing the output file. Returns 0 on success.
proc port_cmd {args} {
    global output_file portsrc test_tclsh top_srcdir fixtures

    set output [file normalize $output_file]
    close [open $output w]
    set oldpwd [pwd]
    cd $fixtures
    set result [catch {
        without_darwintrace_env {
            with_portsrc $portsrc {
                exec -ignorestderr ${test_tclsh} ${top_srcdir}/src/port/port.tcl -N {*}$args >> $output 2>@1
            }
        }
    }]
    cd $oldpwd
    return $result
}

# Returns 1 if a line of the last port command's output matches the
# glob pattern.
proc output_has {pattern} {
    global output_file

    set fd [open $output_file r]
    set lines [split [read $fd] \n]
    close $fd
    return [expr {[lsearch -glob $lines $pattern] != -1}]
}

proc write_file {path content} {
    file mkdir [file dirname $path]
    set fd [open $path w]
    puts -nonewline $fd $content
    close $fd
}

# Writes a Portfile for a test port called name in the fixtures
# directory, with body appended to some common settings.
proc make_port {name body} {
    global fixtures
    write_file ${fixtures}/${name}/Portfile [string map [list @NAME@ $name] {
PortSystem      1.0
name            @NAME@
version         1
categories      test
maintainers     nomaintainer
description     Test port for target batching
long_description ${description}
homepage        https://www.macports.org/
platforms       darwin
supported_archs noarch
configure.cxx_stdlib
use_configure   no
archive_sites
}]$body
}

# Returns the number of lines in the given file and deletes it, or
# returns 0 if it does not exist.
proc evals {path} {
    if {![file exists $path]} {
        return 0
    }
    set fd [open $path r]
    set n [llength [split [string trim [read $fd]] \n]]
    close $fd
    file delete $path
    return $n
}

# Returns 1 if the given test port is installed and active.
proc port_active {name} {
    global test_root
    return [file exists ${test_root}/opt/local/share/${name}/installed]
}


# Test cases
test relative_file_urls {
    Regression test for installing several ports given as relative file
    URLs: auto-clean changes the working directory, which must be
    restored before the next port is opened.
} -body {
    foreach name {batching-p1 batching-p2} {
        make_port $name {
distfiles
build {}
destroot {
    xinstall -d ${destroot}${prefix}/share/${name}
    close [open ${destroot}${prefix}/share/${name}/installed w]
}
}
    }
    if {[port_cmd install ./batching-p1 ./batching-p2] != 0} {
        return "FAIL: install failed"
    }
    foreach name {batching-p1 batching-p2} {
        if {![port_active $name]} {
            return "FAIL: $name not installed"
        }
    }
    return "Both installed."
} -result "Both installed."

test livecheck_hint_error_processall {
    Regression test for a livecheck whose background fetch cannot be
    started: with -p, the error is reported by the livecheck itself and
    the next port is still checked.
} -body {
    global test_root fixtures
    # A livecheck type whose defaults fail to load.
    write_file ${test_root}/ports/_resources/port1.0/livecheck/broken.tcl {
error "broken livecheck type"
}
    write_file ${fixtures}/livecheck.html "batching-lc-good-2.tar.gz\n"
    make_port batching-lc-broken {
livecheck.type  broken
}
    make_port batching-lc-good "
livecheck.type  regex
livecheck.url   file://${fixtures}/livecheck.html
livecheck.regex {batching-lc-good-(\[0-9.\]+)\\.tar}
"
    port_cmd -p livecheck ./batching-lc-broken ./batching-lc-good
    if {![output_has "*could not be loaded*broken.tcl*"]} {
        return "FAIL: error for batching-lc-broken not reported"
    }
    if {![output_has "batching-lc-good seems to have been updated*new version: 2)"]} {
        return "FAIL: batching-lc-good not checked"
    }
    return "Error reported, next port checked."
} -result "Error reported, next port checked."

test target_error_closes_port {
    Regression test for a target that throws an error with -p: the port
    must be closed, so running a command on it again in the same
    process evaluates its Portfile again rather than reusing it.
} -body {
    global test_root fixtures
    # The Portfile appends to this file every time it is evaluated.
    set evalcount ${test_root}/evalcount
    write_file ${fixtures}/batching-mirror-distfile.tar.gz ""
    make_port batching-mirror "
set fd \[open [list $evalcount] a\]
puts \$fd x
close \$fd
master_sites    file://${fixtures}
distname        batching-mirror-distfile
"
    # A regular file where the distfiles directory would be created
    # makes the background fetch throw an error.
    file mkdir ${test_root}/opt/local/var/macports/distfiles
    write_file ${test_root}/opt/local/var/macports/distfiles/batching-mirror ""
    write_file ${fixtures}/twice "mirror ./batching-mirror\nmirror ./batching-mirror\n"

    port_cmd -p mirror ./batching-mirror
    if {![output_has "*Unable to execute port batching-mirror*"]} {
        return "FAIL: mirror did not fail with a thrown error"
    }
    set once [evals $evalcount]
    if {$once == 0} {
        return "FAIL: Portfile was not evaluated"
    }
    port_cmd -p -F twice
    set twice [evals $evalcount]
    if {$twice != 2 * $once} {
        return "FAIL: Portfile evaluated $twice times for two commands, $once times for one"
    }
    return "Portfile evaluated again."
} -result "Portfile evaluated again."

cleanup
cleanupTests
