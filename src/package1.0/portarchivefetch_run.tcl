# -*- coding: utf-8; mode: tcl; tab-width: 4; indent-tabs-mode: nil; c-basic-offset: 4 -*- vim:fenc=utf-8:ft=tcl:et:sw=4:ts=4:sts=4
#
# Copyright (c) 2002 - 2003 Apple Inc.
# Copyright (c) 2004 - 2016, 2018 The MacPorts Project
# All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions
# are met:
# 1. Redistributions of source code must retain the above copyright
#    notice, this list of conditions and the following disclaimer.
# 2. Redistributions in binary form must reproduce the above copyright
#    notice, this list of conditions and the following disclaimer in the
#    documentation and/or other materials provided with the distribution.
# 3. Neither the name of Apple Inc. nor the names of its contributors
#    may be used to endorse or promote products derived from this software
#    without specific prior written permission.
#
# THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
# AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
# IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
# ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
# LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
# CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
# SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
# INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
# CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
# ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
# POSSIBILITY OF SUCH DAMAGE.

package provide portarchivefetch_run 1.0
package require fetch_common 1.0

namespace eval portarchivefetch {

# Checks possible archive files to assemble url lists for later fetching
proc checkarchivefiles {urls} {
    global all_archive_files archivefetch.fulldestpath archive_sites portdbpath
    upvar $urls fetch_urls

    # Define archive directory path
    set archivefetch.fulldestpath [file join ${portdbpath} incoming/verified]
    set archive.rootname [file rootname [get_portimage_name]]

    foreach entry ${archive_sites} {
        # the archive type is used as a tag
        set type [lindex [split $entry :] end]
        if {![info exists seen($type)]} {
            set archive.file "${archive.rootname}.${type}"
            lappend all_archive_files ${archive.file}
            lappend fetch_urls $type ${archive.file}
            set seen($type) 1
        }
    }
}

# Perform the full checksites/checkarchivefiles sequence.
proc checkfiles {urls} {
    upvar $urls fetch_urls

    portfetch::checksites [list archive_sites [list {} ARCHIVE_SITE_LOCAL]] \
                          [list ::portarchivefetch::get_archive_site_urls [get_full_archive_sites_path]]
    checkarchivefiles fetch_urls
}

# Return all signature types that may be used with the configured sites
proc get_all_sigtypes {} {
    global archive_sites
    set sigtypes [dict create]
    foreach site $archive_sites {
        # If the entry is a URL rather than a mirror site name then
        # this will actually extract the URL scheme, but that's OK
        # since it won't exist in the array and will be skipped.
        set site [lindex [split $site :] 0]
        set sigtype [get_archive_site_sigtype [get_full_archive_sites_path] $site]
        if {$sigtype ne {}} {
            dict set sigtypes $sigtype 1
        }
    }
    if {[dict size $sigtypes] > 0} {
        return [dict keys $sigtypes]
    } else {
        # Legacy default
        return rmd160
    }
}

# Verify signature for a fetched archive using any of the public keys
# set for each archive site or in pubkeys.conf.
proc verify_signature {archive_path sig_path} {
    global archive_sites archivefetch.pubkeys

    # Chop off the .TMP before getting extension
    set archivetype [file extension [file rootname $archive_path]]
    set sigtype [file extension $sig_path]
    set pubkeys [dict create]
    foreach site $archive_sites {
        set site_split [split $site :]
        set site [lindex $site_split 0]
        set tag [lindex $site_split end]
        set site_sigtype [get_archive_site_sigtype [get_full_archive_sites_path] $site]
        set site_pubkey [get_archive_site_pubkey [get_full_archive_sites_path] $site]
        if {".$tag" eq $archivetype && $site_sigtype ne {}
            && $site_pubkey ne {}
            && ".$site_sigtype" eq $sigtype
        } then {
            # Use dict to avoid duplicates if a key is added in both
            # the archive site definition and pubkeys.conf.
            dict set pubkeys $site_pubkey 1
        }
    }
    foreach pubkey ${archivefetch.pubkeys} {
        set keytype [file extension $pubkey]
        if {($keytype eq ".pub" && $sigtype eq ".sig") || ($keytype eq ".pem" && $sigtype eq ".rmd160")} {
            dict set pubkeys $pubkey 1
        }
    }

    # Succeed if the signature can be verified with any of the keys
    foreach pubkey [dict keys $pubkeys] {
        if {($sigtype eq ".sig" && [verify_signature_signify $archive_path $pubkey $sig_path])
            || ($sigtype eq ".rmd160" && [verify_signature_openssl $archive_path $pubkey $sig_path])
        } then {
            return 1
        }
    }
    return 0
}

proc ensure_dest_dirs {incoming_path} {
    global macportsuser install.user install.group archivefetch.fulldestpath
    if {[getuid] == 0} {
        elevateToRoot "archivefetch"
        set elevated yes
    } else {
        set elevated no
    }

    if {![file isdirectory ${archivefetch.fulldestpath}]} {
        if {[catch {file mkdir ${archivefetch.fulldestpath}} result]} {
            return -code error [format [msgcat::mc "Unable to create archive path: %s"] $result]
        }
    }
    if {![file isdirectory $incoming_path]} {
        if {[catch {file mkdir $incoming_path} result]} {
            return -code error [format [msgcat::mc "Unable to create archive path: %s"] $result]
        }
    }

    if {$elevated} {
        file attributes ${archivefetch.fulldestpath} \
            -owner ${install.user} -group ${install.group}
        file attributes $incoming_path -owner $macportsuser
    }
    file attributes ${archivefetch.fulldestpath} -permissions 0o755
    file attributes $incoming_path -permissions 0o755

    if {$elevated} {
        dropPrivileges
    }
}

# like chownAsRoot but not recursive
proc chown_files {paths owner {group {}}} {
    if {[getuid] != 0} {
        return
    }
    elevateToRoot "archivefetch"
    try {
        set args [list -owner $owner]
        if {$group ne {}} {
            lappend args -group $group
        }
        foreach path $paths {
            file attributes $path {*}$args
        }
    } finally {
        dropPrivileges
    }
}

proc rename_as_root {src dest} {
    if {[getuid] == 0} {
        elevateToRoot "archivefetch"
        set elevated yes
    }
    try {
        file rename -force $src $dest
    } finally {
        if {[info exists elevated]} {
            dropPrivileges
        }
    }
}

# Return the path of an archive for this port that is already on disk,
# "yes" if the port is installed with its image extracted to a directory
# (portimage_mode directory), or "" if there is neither.
proc existing_archive {} {
    global force_archive_refresh subport version revision portvariants
    set include_installed [expr {![tbool force_archive_refresh]}]
    set archive_path [find_portarchive_path $include_installed]
    if {$archive_path eq "" && $include_installed
        && [registry_exists $subport $version $revision $portvariants]
        && [file isdirectory [file rootname [get_portimage_path]]]} {
        return yes
    }
    return $archive_path
}

# Perform a standard fetch, assembling fetch urls from
# the listed url variable and associated archive file
proc fetchfiles {{async no} args} {
    global UI_PREFIX archivefetch.fulldestpath archivefetch.user \
           archivefetch.password archivefetch.use_epsv \
           archivefetch.ignore_sslcert archive.subdir portverbose \
           ports_binary_only portdbpath \
           subport macportsuser install.user install.group
    variable archivefetch_urls
    variable ::portfetch::urlmap
    variable async_job
    variable async_logid

    if {[info exists async_job]} {
        if {$async} {
            # Async fetch already started
            return 0
        }
        lassign $async_job jobid tmpfiles
        unset async_job
        # Fetch was started asynchronously, wait for job to finish
        if {![curlwrap_async_is_complete $jobid]} {
            # Display progress for this fetch while waiting for it to finish
            curlwrap_async_show_progress $jobid
            # Loop with a reasonable timeout so we don't wait too long
            # to handle events like signals.
            while {![curlwrap_async_is_complete $jobid 500]} {}
        }
        lassign [curlwrap_async_result $jobid] status result
        if {$status != 0} {
            file delete {*}$tmpfiles
            if {[tbool ports_binary_only] || [_archive_available]} {
                error "Failed to fetch archive for [option subport]: $result"
            } else {
                variable attempted 1
                return 0
            }
        }
        set async_done 1
    } else {
        set async_done 0
    }

    set incoming_path [file join ${portdbpath} incoming]
    ensure_dest_dirs $incoming_path

    set fetch_options [list]
    set credentials {}
    if {[string length ${archivefetch.user}] || [string length ${archivefetch.password}]} {
        set credentials ${archivefetch.user}:${archivefetch.password}
    }
    if {${archivefetch.use_epsv} ne "yes"} {
        lappend fetch_options "--disable-epsv"
    }
    if {${archivefetch.ignore_sslcert} ne "no"} {
        lappend fetch_options "--ignore-ssl-cert"
    }
    if {!$async} {
        if {$portverbose eq "yes"} {
            lappend fetch_options "--progress"
            lappend fetch_options "builtin"
        } else {
            lappend fetch_options "--progress"
            lappend fetch_options "ui_progress_download"
        }
    }
    set sorted no

    set existing_archive [existing_archive]

    foreach {url_var archive} $archivefetch_urls {
        if {![file isfile ${archivefetch.fulldestpath}/${archive}] && $existing_archive eq ""} {
            if {$async} {
                # Skip if something else is already fetching this file
                if {[curlwrap_async_file_is_in_progress ${incoming_path}/${archive}]} {
                    return 0
                }
            } elseif {!$async_done} {
                ui_info "$UI_PREFIX [format [msgcat::mc "%s doesn't seem to exist in %s"] $archive ${archivefetch.fulldestpath}]"
            }
            if {![file writable $incoming_path]} {
                return -code error [format [msgcat::mc "%s must be writable"] $incoming_path]
            }
            if {!$sorted} {
                # Wait for 2 of the pings we started (if any) to complete, timeout of 500 ms
                wait_for_pings "$subport archives" 2 500
                portfetch::sortsites archivefetch_urls archive_sites
                set sorted yes
            }
            if {![info exists urlmap($url_var)]} {
                ui_error [format [msgcat::mc "No defined site for tag: %s, using archive_sites"] $url_var]
                set urlmap($url_var) $urlmap(archive_sites)
            }
            if {![info exists sigtypes]} {
                set sigtypes [get_all_sigtypes]
            }
            set archive_tmp_path ${incoming_path}/${archive}.TMP
            set failed_sites 0
            set archive_fetched [expr {$async_done ? [file isfile $archive_tmp_path] : 0}]
            set lastError ""
            set sig_fetched 0
            if {$async_done} {
                foreach sigtype $sigtypes {
                    set signature ${incoming_path}/${archive}.${sigtype}
                    if {[file isfile $signature] && [file size $signature] > 0} {
                        set sig_fetched 1
                        break
                    }
                }
            }
            if {$async} {
                file delete -force $archive_tmp_path
                touch $archive_tmp_path
                set tmpfiles [list $archive_tmp_path]
                foreach sigtype $sigtypes {
                    set sigpath ${incoming_path}/${archive}.${sigtype}
                    lappend tmpfiles $sigpath
                    file delete -force $sigpath
                    touch $sigpath
                }
                chown_files $tmpfiles $macportsuser
                if {[tbool ports_binary_only] || [_archive_available]} {
                    set this_urlmap $urlmap($url_var)
                    set maxfails 0
                } else {
                    set this_urlmap [lrange $urlmap($url_var) 0 2]
                    set maxfails 3
                }
                set jobid [curlwrap_async fetch_archive $credentials $fetch_options $this_urlmap \
                        [lmap site $this_urlmap {portfetch::assemble_url \
                        [expr {[string index $site end] eq "/" ? $site : "${site}/"}]${archive.subdir} $archive}] \
                        ${incoming_path}/${archive} $sigtypes $maxfails $async_logid]
                set async_job [list $jobid $tmpfiles]
                return 0
            } else {
                foreach site $urlmap($url_var) {
                    set orig_site $site
                    if {[string index $site end] ne "/"} {
                        append site /
                    }
                    append site ${archive.subdir}
                    set file_url [portfetch::assemble_url $site $archive]
                    # fetch archive
                    if {!$archive_fetched} {
                        ui_msg "$UI_PREFIX [format [msgcat::mc "Attempting to fetch %s from %s"] $archive ${site}]"
                        try {
                            curlwrap fetch $orig_site $credentials {*}$fetch_options $file_url $archive_tmp_path
                            set archive_fetched 1
                        } trap {POSIX SIG SIGINT} {_ eOptions} {
                            ui_debug [msgcat::mc "Aborted fetching archive due to SIGINT"]
                            file delete -force $archive_tmp_path
                            throw [dict get $eOptions -errorcode] [dict get $eOptions -errorinfo]
                        } trap {POSIX SIG SIGTERM} {_ eOptions} {
                            ui_debug [msgcat::mc "Aborted fetching archive due to SIGTERM"]
                            file delete -force $archive_tmp_path
                            throw [dict get $eOptions -errorcode] [dict get $eOptions -errorinfo]
                        } on error {eMessage} {
                            ui_debug [msgcat::mc "Fetching archive failed: %s" $eMessage]
                            set lastError $eMessage
                            file delete -force $archive_tmp_path
                            incr failed_sites
                            if {$failed_sites > 2 && ![tbool ports_binary_only] && ![_archive_available]} {
                                break
                            }
                        }
                    }
                    # fetch signature
                    if {$archive_fetched && !$sig_fetched} {
                        # TODO: record signature type for each URL somehow
                        foreach sigtype $sigtypes {
                            set signature ${incoming_path}/${archive}.${sigtype}
                            ui_msg "$UI_PREFIX [format [msgcat::mc "Attempting to fetch %s from %s"] ${archive}.${sigtype} $site]"
                            try {
                                curlwrap fetch $orig_site $credentials {*}$fetch_options ${file_url}.${sigtype} $signature
                                set sig_fetched 1
                                break
                            } trap {POSIX SIG SIGINT} {_ eOptions} {
                                ui_debug [msgcat::mc "Aborted fetching archive due to SIGINT"]
                                file delete -force $archive_tmp_path $signature
                                throw [dict get $eOptions -errorcode] [dict get $eOptions -errorinfo]
                            } trap {POSIX SIG SIGTERM} {_ eOptions} {
                                ui_debug [msgcat::mc "Aborted fetching archive due to SIGTERM"]
                                file delete -force $archive_tmp_path $signature
                                throw [dict get $eOptions -errorcode] [dict get $eOptions -errorinfo]
                            } on error {eMessage} {
                                ui_debug [msgcat::mc "Fetching archive signature failed: %s" $eMessage]
                                set lastError $eMessage
                                file delete -force $signature
                            }
                        }
                        if {$sig_fetched} {
                            break
                        }
                    }
                }
                if {$archive_fetched && $sig_fetched} {
                    fileAttrsAsRoot $archive_tmp_path [list -owner ${install.user} -group ${install.group} -permissions 0o644]
                    set verified [verify_signature $archive_tmp_path $signature]
                    file delete -force $signature
                    if {!$verified} {
                        # fall back to building from source (or error out later if binary only mode)
                        ui_warn "Failed to verify signature for archive!"
                        file delete -force $archive_tmp_path
                        break
                    } else {
                        if {[catch {rename_as_root $archive_tmp_path ${archivefetch.fulldestpath}/${archive}} result]} {
                            ui_debug "$::errorInfo"
                            return -code error "Failed to move downloaded archive into place: $result"
                        }
                        set archive_exists 1
                        break
                    }
                }
            }
        } elseif {$async} {
            return 0
        } else {
            set archive_exists 1
            break
        }
    }
    if {[info exists archive_exists]} {
        # modify state file to skip remaining phases up to destroot
        global target_state_fd
        foreach target {archivefetch fetch checksum extract patch configure build destroot} {
            write_statefile target "org.macports.${target}" $target_state_fd
        }
        # Cancel any async distfile fetch that may be in progress
        catch {portfetch::_async_cleanup}
        return 0
    }
    if {[tbool ports_binary_only] || [_archive_available]} {
        global version revision portvariants
        if {[info exists lastError] && $lastError ne ""} {
            error [msgcat::mc "version @${version}_${revision}${portvariants}: %s" $lastError]
        } else {
            error "version @${version}_${revision}${portvariants}"
        }
    } else {
        variable attempted 1
        return 0
    }
}

# Check if all archives are already present.
proc archives_present {} {
    global archivefetch.fulldestpath
    variable archivefetch_urls

    set existing_archive [existing_archive]

    foreach {url_var archive} $archivefetch_urls {
        if {![file isfile ${archivefetch.fulldestpath}/${archive}] && $existing_archive eq ""} {
            return 0
        }
    }
    return 1
}

proc start_pings {} {
    variable archivefetch_urls
    variable ::portfetch::urlmap
    global subport
    # ping hosts that are not in the cache yet
    foreach {url_var archive} $archivefetch_urls {
        if {[info exists urlmap($url_var)]} {
            async_ping_start $urlmap($url_var) "$subport archives"
        }
    }
}

proc check_destroot_done {} {
    global destroot
    set ret 0
    if {[file isdirectory $destroot]} {
        global target_state_fd
        if {![info exists target_state_fd]} {
            set target_state_fd [open_statefile]
            set closefd 1
        }
        set ret [check_statefile target org.macports.destroot $target_state_fd]
        if {[info exists closefd]} {
            close $target_state_fd
            unset target_state_fd
        }
    }
    return $ret
}

proc _archivefetch_start {quiet} {
    variable archivefetch_urls
    global UI_PREFIX subport all_archive_files \
           ports_source_only ports_binary_only
    if {![tbool ports_source_only] && ([tbool ports_binary_only] ||
            ![check_destroot_done])} {
        checkfiles archivefetch_urls
    }
    if {[info exists all_archive_files] && [llength $all_archive_files] > 0} {
        if {![archives_present]} {
            start_pings
        }
        if {!$quiet} {
            ui_msg "$UI_PREFIX [format [msgcat::mc "Fetching archive for %s"] $subport]"
        }
    } elseif {[tbool ports_binary_only]} {
        error "Binary-only mode requested with no usable archive sites configured"
    }
    portfetch::check_dns
}

proc archivefetch_start {args} {
    _archivefetch_start no
}

# Main archive fetch routine
# just calls the standard fetchfiles procedure
proc archivefetch_main {args} {
    global all_archive_files
    if {[info exists all_archive_files] && [llength $all_archive_files] > 0} {
        # Fetch the files
        fetchfiles
    }
    return 0
}

}
