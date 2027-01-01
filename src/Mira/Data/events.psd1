# Event code catalog (plan section 5.10 and Appendix B): the default level of every event code.
# Levels: Debug, Information, Warning, Error. The message and remediation texts of each code live in
# en-US/Mira.Strings.psd1. A unit test checks that every code used in src/ is in both files and that
# both files hold the same codes. Each task adds the codes it starts to use.
@{
    ARP_COMPLETED               = 'Information'
    ARP_READ_FAILED             = 'Warning'
    ARP_STARTED                 = 'Information'
    ARP_UNSUPPORTED_PLATFORM    = 'Warning'
    CONFIG_INVALID              = 'Error'
    CONFIG_UNKNOWN_KEY          = 'Warning'
    # One per device, so the user can check whether the comparison is right.
    DIFF_AMBIGUOUS_MATCH        = 'Warning'
    # The level of Compare-MiraScan. A scan logs it as Information: a first scan is normal (decision 2026-12-30).
    DIFF_NO_REFERENCE           = 'Warning'
    DIFF_SCOPE_MISMATCH         = 'Warning'
    ICMP_COMPLETED              = 'Information'
    ICMP_ERROR                  = 'Debug'
    ICMP_STARTED                = 'Information'
    # One per chassis id and one per address, so the user can find the devices.
    IDENTITY_CHASSIS_CONFLICT   = 'Warning'
    IDENTITY_IP_CONFLICT        = 'Warning'
    # Once per scan.
    IDENTITY_MERGED             = 'Information'
    LOG_PRUNE_FAILED            = 'Warning'
    LOG_WRITE_FAILED            = 'Warning'
    SCAN_LOCKED                 = 'Error'
    SCOPE_EXCLUDED              = 'Information'
    SCOPE_TOO_LARGE             = 'Error'
    # The scan history skips the file. A command that needs this scan fails with the same code.
    SNAPSHOT_INVALID            = 'Warning'
    # Each time an old snapshot is read, because the stored file stays as it is.
    SNAPSHOT_MIGRATED           = 'Information'
    SNAPSHOT_NOT_FOUND          = 'Error'
    # Once per scan that removes snapshots. A snapshot that cannot be removed is a warning.
    SNAPSHOT_PRUNED             = 'Information'
    SNAPSHOT_SAVED              = 'Information'
    SNAPSHOT_VERSION_UNSUPPORTED = 'Error'
    # The agent answered, so the user can act: a credential that does not match, or missing data.
    SNMP_AUTH_FAILED            = 'Warning'
    SNMP_COMPLETED              = 'Information'
    SNMP_DATA_LIMIT_EXCEEDED    = 'Warning'
    SNMP_DECODE_ERROR           = 'Warning'
    SNMP_DEVICE_BUDGET_EXCEEDED = 'Warning'
    SNMP_NO_PRIVACY             = 'Warning'
    # One per further address of a device. It explains why that address has less data (decision 2026-12-23).
    SNMP_SAME_DEVICE            = 'Debug'
    SNMP_STARTED                = 'Information'
    # Per address and credential. Most hosts that answer ping run no SNMP (decision 2026-12-22).
    SNMP_TIMEOUT                = 'Debug'
    SNMP_UNREACHABLE            = 'Debug'
    # Once per scan (plan section 7.6).
    SNMP_V2C_IN_USE             = 'Information'
    SNMP_WALK_PARTIAL           = 'Warning'
    STORAGE_FOLDER_UNSAFE       = 'Error'
    STORAGE_ROOT_EXPOSED        = 'Warning'
    # One per router. A router normally knows hosts outside the scope (decision 2026-12-23).
    TARGET_OUT_OF_SCOPE         = 'Information'
    VENDOR_PROFILE_INVALID      = 'Warning'
    # One per device, for somebody who writes a profile (decision 2026-12-23).
    VENDOR_PROFILE_SELECTED     = 'Debug'
}
