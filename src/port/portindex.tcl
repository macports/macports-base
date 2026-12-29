#!@TCLSH@
# -*- coding: utf-8; mode: tcl; tab-width: 4; indent-tabs-mode: nil; c-basic-offset: 4 -*- vim:fenc=utf-8:ft=tcl:et:sw=4:ts=4:sts=4
# Traverse through all ports, creating an index and archiving port directories
# if requested

package require macports
package require Thread

# Globals
set full_reindex 0
set permit_error 0
set stats [dict create \
           total 0 \
           failed 0 \
           skipped 0]
set extended_mode 0
array set ui_options        [list ports_no_old_index_warning 1]
array set global_options    [list ports_no_load_quick_index 1]
set var_overrides           [list]

# Pass global options into mportinit
mportinit ui_options global_options

# Standard procedures
proc print_usage {} {
    puts "Usage: $::argv0 \[-defx\] \[-o output directory\] \[-p plat_ver_arch\] \[directory\]"
    puts "-d:\tOutput debugging information"
    puts "-e:\tExit code indicates if ports failed to parse"
    puts "-f:\tDo a full re-index instead of updating"
    puts "-o:\tOutput all files to specified directory"
    puts "-p:\tPretend to be on another platform"
    puts "-q:\tQuiet mode - only output errors and summary"
    puts "-x:\tInclude extra (optional) information in the PortIndex, like variant description and port notes."
}

# Code that runs in worker threads
set worker_init_script {

package require macports
package require Thread

proc _write_index_from_portinfo {portinfo {subports {}}} {
    global keepkeys portindex_outfd
    set keep_portinfo [dict filter $portinfo script {key val} {
        dict exists $keepkeys $key
    }]

    if {[llength $subports] > 0} {
        dict set keep_portinfo subports $subports
    }

    set offset [tell $portindex_outfd]
    set len [expr {[string length $keep_portinfo] + 1}]
    puts $portindex_outfd [string cat [list [dict get $portinfo name] $len] \n $keep_portinfo]
    return $offset
}

proc _open_port {portdir {subport {}}} {
    global macports::prefix macports::prefix_frozen directory
    # Make sure $prefix expands to '${prefix}' so that the PortIndex is
    # portable across prefixes, see https://trac.macports.org/ticket/53169 and
    # https://trac.macports.org/ticket/17182.
    try {
        set prefix {${prefix}}
        set port_options [expr {$subport ne {} ? [dict create subport $subport] : {}}]
        set mport [mportopen file://[file join $directory $portdir] $port_options]
    } finally {
        # Restore prefix to the previous value
        set prefix $prefix_frozen
    }

    set portinfo [mportinfo $mport]
    mportclose $mport

    dict set portinfo portdir $portdir
    return $portinfo
}

proc pindex {portdir {subport {}}} {
    try {
        set portinfo [_open_port $portdir $subport]
        # if this is not a subport, get this portfile's subports (if any)
        set subports [expr {$subport eq {} && [dict exists $portinfo subports] ? [dict get $portinfo subports] : {}}]
        set offset [_write_index_from_portinfo $portinfo $subports]

        return [list 0 $offset $subports]
    } on error {eMessage} {
        return [list 1 $eMessage]
    }
}

proc pindex_multi {portlist} {
    global portindex_main_tid portindex_thread_num portindex_outfd \
           portindex_must_flush
    set pending_subports [list]
    set ret [list]
    set batchsize [llength $portlist]
    foreach {portdir subport} $portlist {
        lassign [pindex $portdir $subport] status offset_or_msg subports
        # status: 0 = success, 1 = fail
        lappend ret [list $portdir $subport $status $offset_or_msg $subports]
        if {!$status} {
            foreach newsubport $subports {
                lappend pending_subports $portdir $newsubport
            }
        }
    }
    if {[llength $pending_subports] > $batchsize} {
        set excess_subports [lrange $pending_subports $batchsize end]
        set pending_subports [lrange $pending_subports 0 ${batchsize}-1]
        thread::send -async $portindex_main_tid [list _queue_subports $excess_subports]
    }
    foreach {portdir subport} $pending_subports {
        lappend ret [list $portdir $subport {*}[pindex $portdir $subport]]
    }
    if {$portindex_must_flush} {
        chan flush $portindex_outfd
    }
    thread::send -async $portindex_main_tid [list _report_completion $portindex_thread_num $ret]
}

proc _start_flushing {} {
    global portindex_must_flush portindex_outfd
    set portindex_must_flush 1
    chan flush $portindex_outfd
}

}
# End worker_init_script

proc _queue_subports {subports} {
    global pending_ports offset_map
    foreach {portdir subport} $subports {
        dict set offset_map $subport {}
        lappend pending_ports $portdir $subport
        split_batches
    }
}

proc _report_completion {thread_num statuses} {
    global pending_completions threadid_map available_threads
    lappend pending_completions [list $thread_num $statuses]
    lappend available_threads [dict get $threadid_map $thread_num]
}

proc _read_index {offset fd} {
    seek $fd $offset
    gets $fd in_line
    lassign $in_line name len
    set out_line [read $fd [expr {$len - 1}]]

    return [list $name $len $out_line]
}

proc _write_index {name len line} {
    global fd
    puts $fd [string cat [list $name $len] \n $line]
}

proc init_threads {} {
    global worker_init_script keepkeys ui_options global_options \
           var_overrides directory pending_ports pending_batches \
           batch_size pending_completions max_threads thread_count \
           available_threads threadid_map fd_map flush_output

    set ui_options_dict [array get ui_options]
    if {![dict exists $ui_options_dict ports_debug]} {
        dict set ui_options_dict ports_quiet yes
    }

    append worker_init_script \n \
        [list set portindex_main_tid [thread::id]] \n \
        [list set keepkeys $keepkeys] \n \
        [list array set ui_options $ui_options_dict] \n \
        [list array set global_options [array get global_options]] \n \
        [list set directory $directory] \n \
        [list set portindex_must_flush 0] \n \
        [list mportinit ui_options global_options]
    if {[llength $var_overrides] > 0} {
        append worker_init_script \
            \n [list macports::override_vars $var_overrides]
    }
    append worker_init_script \n [list thread::wait]

    set available_threads [list]
    set threadid_map [dict create]
    set fd_map [dict create]
    set flush_output 0
    set thread_count 0
    set pending_ports [list]
    set pending_batches [list]
    set pending_completions [list]
    set batch_size 4
    set max_threads [expr {min([macports::get_parallel_jobs 0], 6)}]
}

# Return the ID of a thread that is available for use, or an empty
# string if no threads are available. Creates new threads up to the
# maximum if needed.
proc get_available_thread {} {
    global available_threads
    # Look for an idle thread.
    if {[llength $available_threads] > 0} {
        return [lpop available_threads end]
    }
    # Create a new thread if possible.
    global max_threads thread_count
    if {$thread_count < $max_threads} {
        global worker_init_script tempportindex threadid_map fd_map flush_output
        set free_tid [thread::create -preserved $worker_init_script]
        incr thread_count
        set perthread_init_script [list set portindex_thread_num $thread_count]
        append perthread_init_script \n \
            [list set portindex_outpath ${tempportindex}${thread_count}] \n \
            {set portindex_outfd [open $portindex_outpath w]}
        if {$flush_output} {
            append perthread_init_script \n \
                [list _start_flushing]
        }
        thread::send $free_tid $perthread_init_script
        dict set threadid_map $thread_count $free_tid
        dict set fd_map $thread_count [open ${tempportindex}${thread_count} r]
        return $free_tid
    }
    return {}
}

proc handle_completed_jobs {completion} {
    global offset_map stats ui_options
    lassign $completion thread_num statuses
    set print [expr {![info exists ui_options(ports_quiet)]}]
    foreach status_vec $statuses {
        dict incr stats total
        lassign $status_vec portdir subport status offset_or_msg subports
        if {$print && $subport eq {}} {
            puts "Adding port $portdir"
        }
        set key [expr {$subport ne {} ? $subport : $portdir}]
        # 0 = success, 1 = fail
        if {$status == 0} {
            set val [list $thread_num $offset_or_msg]
            if {[llength $subports] > 0} {
                if {$print} {
                    foreach sp $subports {
                        puts "Adding subport $sp"
                    }
                }
                lappend val $subports
            }
            dict set offset_map $key $val
        } else {
            dict incr stats failed
            set subportmsg [expr {$subport ne {} ? " with subport '${subport}'" : {}}]
            puts stderr "Failed to parse file $portdir/Portfile${subportmsg}: $offset_or_msg"
            dict unset offset_map $key
        }
    }
}

# Handle an existing PortIndex entry if possible
proc _try_existing {portdir} {
    global directory oldfd qindex full_reindex newest oldmtime

    set qname [string tolower [file tail $portdir]]
    set portfile [file join $directory $portdir Portfile]
    set mtime [file mtime $portfile]
    if {$mtime > $newest} {
        set newest $mtime
    }

    # try to reuse the existing entry if it's still valid
    if {$full_reindex != 1 && [dict exists $qindex $qname] && $oldmtime >= $mtime} {
        global ui_options
        macports_try -pass_signal {
            set offset [dict get $qindex $qname]
            lassign [_read_index $offset $oldfd] name len portinfo

            # reuse entry if it was made from the same portdir
            if {[dict exists $portinfo portdir] && [dict get $portinfo portdir] eq $portdir} {
                set port_offset_info [list 0 $offset]

                # handle any subports
                set subports_ok 1
                set subport_offset_info [list]
                if {[dict exists $portinfo subports]} {
                    set subports [dict get $portinfo subports]
                    if {[llength $subports] > 0} {
                        lappend port_offset_info $subports
                        foreach subport $subports {
                            set qname [string tolower $subport]
                            if {![dict exists $qindex $qname]} {
                                set subports_ok 0
                                break
                            }
                            set offset [dict get $qindex $qname]
                            lassign [_read_index $offset $oldfd] name len portinfo
                            if {[string tolower $name] ne $qname
                                || ![dict exists $portinfo portdir]
                                || [dict get $portinfo portdir] ne $portdir} {
                                set subports_ok 0
                                break
                            }
                            lappend subport_offset_info $subport [list 0 $offset]
                        }
                    }
                }

                if {$subports_ok} {
                    if {[info exists ui_options(ports_debug)]} {
                        puts "Reusing existing entry for $portdir"
                    }
                    global offset_map stats
                    dict set offset_map $portdir $port_offset_info
                    dict incr stats skipped
                    foreach {subport offset_info} $subport_offset_info {
                        dict set offset_map $subport $offset_info
                        dict incr stats skipped
                    }
                    return 0
                }
            }
        } on error {} {
            ui_warn "Failed to open old entry for ${portdir}, making a new one"
            if {[info exists ui_options(ports_debug)]} {
                puts "$::errorInfo"
            }
        }
    }
    return 1
}

# send new batches to threads and process completed ones
proc process_jobs {} {
    global pending_batches pending_completions thread_resultvar

    while {[llength $pending_batches] > 0} {
        set tid [get_available_thread]
        if {$tid ne {}} {
            thread::send -async $tid [list pindex_multi [lpop pending_batches 0]] thread_resultvar
        } else {
            break
        }
    }

    while {[llength $pending_completions] > 0} {
        handle_completed_jobs [lpop pending_completions 0]
    }
}

proc split_batches {{allow_undersize 0}} {
     global pending_ports pending_batches batch_size
     set minsize [expr {$allow_undersize ? 1 : $batch_size}]
     if {[llength $pending_ports] >= $minsize} {
        lappend pending_batches $pending_ports
        set pending_ports [list]
    }
}

# post new job to the queue
proc pindex_queue {portdir} {
    global pending_ports offset_map

    if {[_try_existing $portdir]} {
        # Portfile needs to be parsed
        dict set offset_map $portdir {}
        lappend pending_ports $portdir {}
        split_batches
    }

    update
    macports::check_signals
    process_jobs
}

# get offset info for port specified by key, waiting for job completion as needed
proc get_port_offset {key} {
    global offset_map available_threads thread_count thread_resultvar
    set val [dict get $offset_map $key]
    while {$val eq {}} {
        if {[llength $available_threads] == $thread_count} {
            # queue any remaining undersized batch
            split_batches 1
            process_jobs
        }
        vwait thread_resultvar
        macports::check_signals
        process_jobs
        set val [dict get $offset_map $key]
    }
    return $val
}

proc gather_entries {} {
    global offset_map threadid_map tempportindex flush_output oldfd fd_map
    if {[info exists oldfd]} {
        dict set fd_map 0 $oldfd
    }
    set flush_output 1
    foreach tid [dict values $threadid_map] {
        thread::send $tid [list _start_flushing]
    }
    # start writing out entries, waiting for job completion as needed
    foreach key [dict keys $offset_map] {
        if {![dict exists $offset_map $key]} {
            continue
        }
        lassign [get_port_offset $key] thread_num offset subports
        _write_index {*}[_read_index $offset [dict get $fd_map $thread_num]]
        foreach subport $subports {
            if {![dict exists $offset_map $subport]} {
                continue
            }
            lassign [get_port_offset $subport] thread_num offset
            _write_index {*}[_read_index $offset [dict get $fd_map $thread_num]]
            dict unset offset_map $subport
        }
    }
    foreach tid [dict values $threadid_map] {
        thread::release $tid
    }
}

if {$argc > 8} {
    print_usage
    exit 1
}

proc parse_args {} {
    global argc argv
    for {set i 0} {$i < $argc} {incr i} {
        set arg [lindex $argv $i]
        switch -glob -- $arg {
            -d { # Turn on debug output
                global ui_options
                set ui_options(ports_debug) yes
            }
            -e { # Non-zero exit code on errors
                global permit_error
                set permit_error 1
            }
            -f { # Completely rebuild index
                global full_reindex
                set full_reindex 1
            }
            -o { # Set output directory
                incr i
                global outdir
                if {[string index [lindex $argv $i] 0] ne "/"} {
                    set outdir [file join [pwd] [lindex $argv $i]]
                } else {
                    set outdir [lindex $argv $i]
                }
            }
            -p { # Simulate platform
                global var_overrides
                incr i
                set plat_arg [lindex $argv $i]
                if {[string match file:* $plat_arg]} {
                    # Read variables to override from a file
                    set filename [string range $plat_arg [string first : $plat_arg]+1 end]
                    set fd [open $filename r]
                    gets $fd var_overrides
                    close $fd
                } else {
                    # Use basic variable overrides based on platform name
                    set platlist [split $plat_arg _]
                    if {[llength $platlist] != 3} {
                        puts stderr "Platform specifier should be of the form plat_ver_arch"
                        print_usage
                        exit 1
                    }
                    set os_platform [lindex $platlist 0]
                    set os_major [lindex $platlist 1]
                    if {$os_platform eq "macosx"} {
                        set cxx_stdlib [expr {$os_major < 10 ? "libstdc++" : "libc++"}]
                        lappend var_overrides os_subplatform $os_platform \
                                              cxx_stdlib $cxx_stdlib
                        set os_platform darwin
                    }
                    set os_arch [lindex $platlist 2]
                    lappend var_overrides os_platform $os_platform \
                                          os_major $os_major \
                                          os_version ${os_major}.0.0 \
                                          os_arch $os_arch
                }
            }
            -q { # Enable quiet mode
                global ui_options
                set ui_options(ports_quiet) yes
            }
            -x { # Build extended portindex (include extra information , eg.: notes, variant description, conflicts etc.)
                global extended_mode
                set extended_mode 1
            }
            -* {
                puts stderr "Unknown option: $arg"
                print_usage
                exit 1
            }
            default {
                global directory
                if {[string index $arg 0] ne "/"} {
                    set directory [file join [pwd] $arg]
                } else {
                    set directory $arg
                }
            }
        }
    }
}
parse_args

if {![info exists directory]} {
    set directory .
}

# cd to input directory
if {[catch {cd $directory} result]} {
    puts stderr "$result"
    exit 1
} else {
    set directory [pwd]
}

# Set output directory to full path
if {[info exists outdir]} {
    if {[catch {file mkdir $outdir} result]} {
        puts stderr "$result"
        exit 1
    }
    if {[catch {cd $outdir} result]} {
        puts stderr "$result"
        exit 1
    } else {
        set outdir [pwd]
    }
} else {
    set outdir $directory
}

puts "Creating port index in $outdir"
set outpath [file join $outdir PortIndex]
# open old index for comparison
set qindex ""
if {[file isfile $outpath]} {
    set oldmtime [file mtime $outpath]
    set attrlist [list -permissions]
    if {[getuid] == 0} {
        lappend attrlist -owner -group
    }
    foreach attr $attrlist {
        lappend oldattrs $attr [file attributes $outpath $attr]
    }
    set newest $oldmtime
    if {![catch {open $outpath r} oldfd]} {
        if {![file isfile ${outpath}.quick]} {
            catch {set qindex [dict create {*}[mports_generate_quickindex ${outpath}]]}
        } elseif {![catch {open ${outpath}.quick r} quickfd]} {
            catch {set qindex [dict create {*}[read -nonewline $quickfd]]}
            close $quickfd
        }
    }
} else {
    set newest 0
    set oldattrs [list -permissions 00644]
}

set tempdir [file tempdir mports.portindex]
set fd [file tempfile tempportindex ${tempdir}/PortIndex.new]

# keys for a normal portindex
set keepkeys [dict create]
foreach key {categories depends_fetch depends_extract depends_patch \
             depends_build depends_lib depends_run depends_test \
             description epoch homepage long_description maintainers \
             name platforms revision variants version portdir \
             replaced_by license installs_libs conflicts known_fail} {
    dict set keepkeys $key 1
}

# additional keys for extended portindex (with extra information)
if {$extended_mode} {
    foreach key {vinfo notes} {
        dict set keepkeys $key 1
    }
}

set exit_fail 0
try {
    init_threads
    # process list of portdirs
    mporttraverse pindex_queue $directory
    # write out results
    gather_entries
} trap {POSIX SIG SIGINT} {} {
    puts stderr "SIGINT received, terminating."
    set exit_fail 1
} trap {POSIX SIG SIGTERM} {} {
    puts stderr "SIGTERM received, terminating."
    set exit_fail 1
} finally {
    if {[info exists fd_map]} {
        foreach mapfd [dict values $fd_map] {
            catch {close $mapfd}
        }
    }
    if {[info exists oldfd]} {
        catch {close $oldfd}
    }
    close $fd
}
if {$exit_fail} {
    exit 1
}

file rename -force $tempportindex $outpath
file delete -force $tempdir
file mtime $outpath $newest
file attributes $outpath {*}$oldattrs
mports_generate_quickindex $outpath
puts "\nTotal number of ports parsed:\t[dict get $stats total]\
      \nPorts successfully parsed:\t[expr {[dict get $stats total] - [dict get $stats failed]}]\
      \nPorts failed:\t\t\t[dict get $stats failed]\
      \nUp-to-date ports skipped:\t[dict get $stats skipped]\n"

if {${permit_error} && [dict get $stats failed] > 0} {
    exit 2
}
