# User-facing texts of MIRA in English (plan section 5.10). A translation is a copy of this file in
# a folder named after its culture, for example nl-BE/Mira.Strings.psd1, with the same keys.
#
# Top-level keys:
#   * Event codes, such as CONFIG_INVALID. Each has a level in Data/events.psd1.
#   * ARGUMENT_ keys: validation messages of public commands. Not event codes.
#   * TEXT_ keys: texts that belong to no single event, such as parts that several events share.
#
# Each entry has a Message, also when the code shows only its cases, so every event code has a text
# of its own for the event as a whole. Event codes and ARGUMENT_ keys also have a
# Remediation. An entry may hold Cases: named variants, each with a Message and an optional
# Remediation. A case without a Remediation uses the Remediation of its entry. Cases also hold the
# parts that a message is built from; those have no closing period.
#
# Texts are .NET format strings: {0}, {1} and so on are filled in by the code. Write a literal brace
# twice, as {{ or }}. A unit test checks that every key and case here is used in src/ and that every
# key and case used in src/ is here.
@{
    ARP_COMPLETED         = @{
        Message     = 'Local ARP table read: {0} of {1} addresses in scope have an entry.'
        Remediation = 'The table holds only hosts that this machine reached recently on its own subnets. Hosts behind a router are found in the ARP table of the router over SNMP.'
    }
    ARP_READ_FAILED       = @{
        Message     = 'MIRA could not read the local ARP table: {0}'
        Remediation = 'MIRA reads the table with Get-NetNeighbor on Windows, ip from iproute2 on Linux and arp on macOS: check that the command is installed and runs for your user. The other steps of the scan still run.'
        Cases       = @{
            ExitCode = @{
                Message     = 'MIRA could not read the local ARP table: ''{0}'' ended with exit code {1}.'
                Remediation = 'Run the command yourself to see its error. The other steps of the scan still run.'
            }
            Entry    = @{
                Message     = 'The ARP entry of {0} has a link-layer address that is not a MAC address: {1}'
                Remediation = 'MIRA keeps the host without a MAC address. A tunnel or another link without Ethernet addresses gives such entries.'
            }
        }
    }
    ARP_STARTED           = @{
        Message     = 'Reading the local ARP table for {0} addresses in scope.'
        Remediation = 'To skip the local ARP table, set Arp.Enabled to $false in mira.config.psd1.'
    }
    ARP_UNSUPPORTED_PLATFORM = @{
        Message     = 'MIRA cannot read the local ARP table on this operating system: {0}'
        Remediation = 'MIRA reads the table on Windows, Linux and macOS. The other steps of the scan still run.'
    }
    CONFIG_INVALID        = @{
        Message     = 'The MIRA configuration is not valid.'
        Remediation = 'Correct the setting named in the message and run the command again.'
        Cases       = @{
            NoLocalDataFolder     = @{
                Message     = 'No local application data folder found for the current user.'
                Remediation = 'Set MIRA_HOME to the full path of the folder MIRA should use, for example $env:MIRA_HOME = ''/srv/mira''.'
            }
            HomeNotFullPath       = @{
                Message     = 'MIRA_HOME ''{0}'' is not a full path.'
                Remediation = 'Set it to the full path of a folder, for example $env:MIRA_HOME = ''/srv/mira'' or $env:MIRA_HOME = Join-Path -Path $HOME -ChildPath ''mira''.'
            }
            TempFolderUnavailable = @{
                Message     = 'MIRA cannot find out the current user id: it could not create a folder in the temporary folder ''{0}''.'
                Remediation = 'Set TMPDIR to a folder you can write to.'
            }
            FileNotDataFile       = @{
                Message     = 'Configuration file ''{0}'' is not a valid PowerShell data file: {1}.'
                Remediation = 'A configuration file holds one hashtable of constant values, for example @{{ Snmp = @{{ TimeoutMs = 5000 }} }}.'
            }
            FileSyntaxError       = @{
                Message = 'syntax error {0} at line {1}, column {2}'
            }
            FileNoHashtable       = @{
                Message = 'it does not hold a hashtable'
            }
            FileNotConstant       = @{
                Message = 'it holds commands, variables or other values that are not constant'
            }
            FileNotFoundOrUnreadable = @{
                Message     = 'Configuration file ''{0}'' was not found or could not be read: {1}'
                Remediation = 'Check that the file exists and that you can read it.'
            }
            FileUnreadable        = @{
                Message     = 'Configuration file ''{0}'' could not be read: {1}'
                Remediation = 'Check that you can read the file and that no other program holds it open.'
            }
            FileNotInFileSystem   = @{
                Message     = 'Configuration file ''{0}'' was not found: it is not a path in the file system.'
                Remediation = 'Give the path of a file, for example -ConfigPath ./mira.config.psd1.'
            }
            FileNotFound          = @{
                Message     = 'Configuration file ''{0}'' was not found.'
                Remediation = 'Check the path given to -ConfigPath.'
            }
            FileIsFolder          = @{
                Message     = 'Configuration file ''{0}'' is not a file.'
                Remediation = 'Remove or rename it, or put the configuration in a file with that name.'
            }
            SettingsInvalid       = @{
                Message     = 'Configuration file ''{0}'' is not valid: {1}.'
                Remediation = 'Correct these settings, or remove them to use the defaults.'
            }
            NotSection            = @{
                Message = '{0} must be a section of settings, such as {0} = @{{ ... }}, got {1}'
            }
            NotInteger            = @{
                Message = '{0} must be a whole number, got {1}'
            }
            IntegerNotExact       = @{
                Message = '{0} must be {1}, got {2}'
            }
            IntegerOutOfRange     = @{
                Message = '{0} must be between {1} and {2}, got {3}'
            }
            NotBoolean            = @{
                Message = '{0} must be $true or $false, got {1}'
            }
            NotChoice             = @{
                Message = '{0} must be one of {1}, got {2}'
            }
            ChoiceListEmpty       = @{
                Message = '{0} must hold at least one of {1}'
            }
            ChoiceListInvalid     = @{
                Message = '{0} must only hold {1}, got {2}'
            }
            ChoiceListRepeated    = @{
                Message = '{0} holds {1} more than once'
            }
            NameListInvalid       = @{
                Message = '{0} must only hold names, addresses or ids that are not empty, got {1}'
            }
            ValueNull             = @{
                Message = '$null'
            }
            ValueText             = @{
                Message = 'text ({0})'
            }
            ValueSection          = @{
                Message = 'a section ({0})'
            }
            ValueList             = @{
                Message = 'a list ({0})'
            }
            ValueScalar           = @{
                Message = '{0} ({1})'
            }
            ValueOther            = @{
                Message = 'a value of type {0}'
            }
        }
    }
    CONFIG_UNKNOWN_KEY    = @{
        Message     = 'Unknown configuration key {0} is ignored.'
        Remediation = 'Check its spelling and the section it is in.'
        Cases       = @{
            InFile = @{
                Message = 'Unknown configuration key {0} in ''{1}'' is ignored.'
            }
        }
    }
    DIFF_AMBIGUOUS_MATCH  = @{
        Message     = 'The device {0} can be more than one device of the reference scan. Number of devices: {1}. Devices, best match first: {2}.'
        Remediation = 'MIRA compares it with the first of these devices that no other device matches better. The message names the first devices. This happens when a network card moved to another device, or when two devices became one.'
    }
    DIFF_NO_REFERENCE     = @{
        Message     = 'The scan {0} has no earlier scan of the same subnets and exclusions to compare with.'
        Remediation = 'This is normal for the first scan of these subnets. Scan them again to see what changed, or choose the scan to compare with yourself: Compare-MiraScan -ReferenceScanId. Get-MiraScan shows the scans and their subnets.'
        Cases       = @{
            NoScans = @{
                Message     = 'There is no stored scan to compare.'
                Remediation = 'Scan your network twice with Start-MiraScan first. If you keep scans in more than one place, check MIRA_HOME.'
            }
        }
    }
    DIFF_SCOPE_MISMATCH   = @{
        Message     = 'The scans {0} and {1} do not have the same subnets and exclusions. Devices can show as added or removed only because one of the scans did not look for them.'
        Remediation = 'Get-MiraScan shows the subnets and exclusions of every scan. Without -ReferenceScanId, Compare-MiraScan chooses an earlier scan with the same ones.'
    }
    ICMP_COMPLETED        = @{
        Message     = 'ICMP sweep finished: {0} of {1} addresses answered a ping.'
        Remediation = 'A host that blocks ping is not found by the sweep. Hosts that answer SNMP or are in the ARP table are still found. Run the scan with -Debug to see each ping that failed with an error.'
    }
    ICMP_ERROR            = @{
        Message     = 'The ping to {0} failed with an error: {1}'
        Remediation = 'Check that this machine may send ICMP echo requests. On Linux, .NET starts the ping program for each ping when it cannot open a raw socket: check that ping is installed.'
        Cases       = @{
            AllFailed  = @{
                Message     = 'Every ping failed with an error ({0} of {1}), so the ICMP sweep found no host. First error: {2}'
                Remediation = 'Check that this machine may send ICMP echo requests. On Linux, .NET starts the ping program for each ping when it cannot open a raw socket: check that ping is installed. The ARP and SNMP steps of the scan still run.'
            }
            SomeFailed = @{
                Message     = '{0} of {1} pings failed with an error, so hosts at those addresses may be missing. First error: {2}'
                Remediation = 'Run the scan with -Debug to see each address and its error. If the error is about resources or processes, lower Icmp.ThrottleLimit in mira.config.psd1.'
            }
        }
    }
    ICMP_STARTED          = @{
        Message     = 'ICMP sweep started. Addresses to ping: {0}. Method: {1}, up to {2} pings at once, timeout {3} ms.'
        Remediation = 'To change the method, the number of pings at once or the timeout, set Icmp.Method, Icmp.ThrottleLimit or Icmp.TimeoutMs in mira.config.psd1.'
    }
    IDENTITY_CHASSIS_CONFLICT = @{
        Message     = 'Different devices use the same LLDP chassis id ''{0}'', so MIRA does not recognize a device by it. Number of results with this id: {1}. Addresses: {2}.'
        Remediation = 'The scan keeps these devices apart. The message names the first addresses. Some devices send the name of an interface as their chassis id: set the LLDP agent to send a MAC address.'
    }
    IDENTITY_IP_CONFLICT  = @{
        Message     = 'More than one device uses the address {0}, so MIRA keeps them apart. Number of devices: {1}. Devices: {2}.'
        Remediation = 'The message names the first devices. A redundant pair of routers can share an address, and an ARP table can hold an old entry. Otherwise, check for two devices with the same IP address.'
    }
    IDENTITY_MERGED       = @{
        Message     = 'Results of all providers merged. Results: {0}. Devices: {1}.'
        Remediation = 'No action is needed. A device gives one result for each provider and address that found it.'
    }
    LOG_PRUNE_FAILED      = @{
        Message     = 'MIRA could not remove the old log folder ''{0}'': {1}'
        Remediation = 'Check that you can delete the folder and the files in it. MIRA tries again after the next scan.'
        Cases       = @{
            LogsFolderNotOwn = @{
                Message     = 'MIRA removes no old logs: the folder ''{0}'' is a symbolic link or belongs to another user.'
                Remediation = 'Replace it with a folder of your own, or set MIRA_HOME to a folder you own.'
            }
        }
    }
    LOG_WRITE_FAILED      = @{
        Message     = 'MIRA could not write {0} entries to the scan log ''{1}'': {2}'
        Remediation = 'Check that the disk has free space and that you can write to the folder. MIRA writes no more entries to the file for the rest of this scan. The verbose, warning and error streams still show them.'
    }
    SCAN_LOCKED           = @{
        Message     = 'Another MIRA scan is using this data store: it holds the lock file ''{0}''.'
        Remediation = 'Wait until the other scan has finished and run the command again. To run two scans at the same time, give each its own data store with MIRA_HOME.'
    }
    SCOPE_EXCLUDED        = @{
        Message     = 'Addresses that the exclusions left out of the scan: {0}. Addresses left to scan: {1}.'
        Remediation = 'If you expected other numbers, check the values given to -Exclude.'
    }
    SCOPE_TOO_LARGE       = @{
        Message     = 'The scan would cover {0} addresses, which is more than the limit of {1}.'
        Remediation = 'Scan smaller subnets or leave out addresses with -Exclude. To raise the limit, set it in mira.config.psd1 in the data root or in the file given to -ConfigPath: @{{ Scope = @{{ MaxAddresses = {0} }} }}.'
        Cases       = @{
            AboveHighestLimit = @{
                Message     = 'The scan would cover {0} addresses, which is more than the limit of {1}.'
                Remediation = 'Scan smaller subnets or leave out addresses with -Exclude. The limit, Scope.MaxAddresses in the configuration file, cannot be higher than {2}.'
            }
        }
    }
    SNAPSHOT_INVALID      = @{
        Message     = 'The snapshot ''{0}'' is not valid: {1}'
        Remediation = 'MIRA cannot use this scan. Restore the file from a backup, or remove it and scan again.'
        Cases       = @{
            Skipped       = @{
                Message     = 'MIRA leaves the snapshot ''{0}'' out of the scan history: {1}'
                Remediation = 'The other scans are not affected. Restore the file from a backup, or remove it.'
            }
            Unreadable    = @{
                Message     = 'The snapshot ''{0}'' cannot be read: {1}'
                Remediation = 'Check that you can read the file and that no other program holds it open.'
            }
            SchemaDamaged = @{
                Message     = 'The snapshot ''{0}'' cannot be checked, because the schema ''{1}'' is missing or damaged.'
                Remediation = 'The schema is a part of the module: install MIRA again.'
            }
            HeaderField   = @{
                Message = 'the field ''{0}'' is missing or not valid'
            }
            IdMismatch    = @{
                Message = 'it says that it holds the scan ''{0}'', which is not the id in its file name'
            }
            UnknownVersion = @{
                Message = 'no version of MIRA made snapshots with schema version {0}'
            }
            MigrationFailed = @{
                Message = 'the upgrade from schema version {0} failed: {1}'
            }
        }
    }
    SNAPSHOT_MIGRATED     = @{
        Message     = 'Snapshot ''{0}'' upgraded from schema version {1} to {2}.'
        Remediation = 'No action is needed. MIRA upgrades the snapshot each time it reads it, and does not change the file.'
    }
    SNAPSHOT_NOT_FOUND    = @{
        Message     = 'There is no snapshot of the scan ''{0}'' in ''{1}''.'
        Remediation = 'Use an id that Get-MiraScan shows. If you keep scans in more than one place, check MIRA_HOME.'
        Cases       = @{
            NoScans = @{
                Message     = 'There is no stored scan.'
                Remediation = 'Scan your network with Start-MiraScan first. If you keep scans in more than one place, check MIRA_HOME.'
            }
        }
    }
    SNAPSHOT_PRUNED       = @{
        Message     = 'Old snapshots removed: {0}. MIRA keeps the newest {1}, and always the two latest of each scope.'
        Remediation = 'To keep more scans, set a higher Storage.SnapshotRetention in mira.config.psd1. With 0, MIRA keeps all.'
        Cases       = @{
            Failed = @{
                Message     = 'MIRA could not remove the old snapshot of the scan ''{0}'': {1}'
                Remediation = 'Check that you can remove the file. MIRA tries again after the next scan.'
            }
        }
    }
    SNAPSHOT_SAVED        = @{
        Message     = 'Scan saved to ''{0}''. Devices: {1}.'
        Remediation = 'No action is needed. The file shows your network layout, so keep it private.'
    }
    SNAPSHOT_VERSION_UNSUPPORTED = @{
        Message     = 'A newer version of MIRA made the snapshot ''{0}'': it has schema version {1}, and this version of MIRA reads up to version {2}.'
        Remediation = 'Update MIRA to use this scan. The other scans are not affected.'
    }
    SNMP_AUTH_FAILED      = @{
        Message     = 'The SNMPv3 agent at {0} refused the credential ''{1}'' with the report {2}.'
        Remediation = 'Check the user name, protocols and passwords of the credential against the SNMPv3 settings of the device.'
        Cases       = @{
            UnknownUserName     = @{
                Message     = 'The SNMPv3 agent at {0} does not know the user name of the credential ''{1}''.'
                Remediation = 'Check the user name of the credential against the SNMPv3 users set up on the device.'
            }
            WrongDigest         = @{
                Message     = 'The SNMPv3 agent at {0} rejected the authentication of the credential ''{1}'': the authentication password or protocol is wrong.'
                Remediation = 'Check -AuthPassword and -AuthProtocol of New-MiraSnmpCredential against the settings of the device. MIRA sends a password with characters outside ASCII as UTF-8, and a device that stores it in another encoding rejects it.'
            }
            DecryptionError     = @{
                Message     = 'The SNMPv3 agent at {0} could not decrypt the requests of the credential ''{1}'': the privacy password or protocol is wrong.'
                Remediation = 'Check -PrivacyPassword and -PrivacyProtocol of New-MiraSnmpCredential against the settings of the device. With SHA1 and AES192 or AES256 this also happens with the right passwords, when the device extends the key in the Blumenthal way, which MIRA does not support. Use SHA256 or longer, or AES128.'
            }
            UnsupportedSecLevel = @{
                Message     = 'The SNMPv3 agent at {0} does not accept the security level of the credential ''{1}''.'
                Remediation = 'Create the credential with privacy (AuthPriv) or without it (AuthNoPriv), as the user is set up on the device.'
            }
            UnknownEngineId     = @{
                Message     = 'The SNMPv3 agent at {0} reported an unknown engine ID for the credential ''{1}'', also after a new discovery.'
                Remediation = 'The engine ID of the device may have changed during the scan, or another device answers at this address. Scan again, and check the SNMPv3 engine settings of the device if it happens again.'
            }
            EmptyReport         = @{
                Message = 'The SNMPv3 agent at {0} refused the credential ''{1}'' with a report that names no reason.'
            }
            NotInTimeWindow     = @{
                Message     = 'The SNMPv3 agent at {0} reported that the requests of the credential ''{1}'' are outside its time window, also after a new discovery.'
                Remediation = 'The engine time of the device may have jumped, for example after a restart during the scan. Scan again, and check the device if it happens again.'
            }
            UntrustedAnswer     = @{
                Message     = 'The answer of {0} to the SNMPv3 credential ''{1}'' does not prove that it comes from a device that knows the credential, so MIRA does not use it.'
                Remediation = 'The answer has no signature or a wrong one, is not encrypted although the credential is, names another user or SNMP engine, or does not belong to the request. Check which device answers at this address: another device may be posing as it, or its SNMPv3 agent has a fault.'
            }
        }
    }
    SNMP_COMPLETED        = @{
        Message     = 'The SNMP step finished. Addresses that answered: {0} of {1}.'
        Remediation = 'Hosts without an SNMP agent do not answer, so this is normal. If you expect more devices, check that SNMP is enabled on them, that they accept requests from this machine and that they have the community or user of a credential.'
    }
    SNMP_DATA_LIMIT_EXCEEDED = @{
        Message     = '{0} sent more SNMP data than the limit of {1} values. Walks that are not complete: {2}.'
        Remediation = 'MIRA keeps the values up to the limit. If the device is a large router and not faulty, raise Snmp.MaxVarbindsPerDevice in mira.config.psd1.'
        Cases       = @{
            LldpNeighbors = @{
                Message     = '{0} lists more LLDP neighbors than the limit of {1}. Number of neighbors left out: {2}.'
                Remediation = 'MIRA keeps the neighbors up to the limit, which is fixed. Real devices have far fewer neighbors, so check the LLDP agent of the device.'
            }
            Size          = @{
                Message     = '{0} sent more SNMP data than the limit of {1} MB. Walks that are not complete: {2}.'
                Remediation = 'MIRA keeps the values up to the limit, which is fixed. A large router stays far below it, so check the SNMP agent of the device.'
            }
        }
    }
    SNMP_DECODE_ERROR     = @{
        Message     = 'The answer of {0} to an SNMP request cannot be read: {1} ({2})'
        Remediation = 'Another service than an SNMP agent may use UDP port {3} of the device, or its agent has a fault. Check the device, or exclude it from the scan. MIRA does not retry this error.'
        Cases       = @{
            Value = @{
                Message     = '{0} sent a value for {1} that MIRA cannot use: ''{2}''. Number of such values: {3}.'
                Remediation = 'MIRA treats these values as unknown and keeps the other data of the device. The SNMP agent of the device may have a fault: check for a firmware update.'
            }
        }
    }
    SNMP_DEVICE_BUDGET_EXCEEDED = @{
        Message     = 'The SNMP walks of {0} used up the time budget of {1} s. Skipped walks: {2}.'
        Remediation = 'The device keeps the data of the walks that finished. If the device is slow but healthy, raise Snmp.DeviceTimeBudgetSeconds in mira.config.psd1.'
    }
    SNMP_NO_PRIVACY       = @{
        Message     = 'SNMP credential ''{0}'' has no privacy password, so its SNMPv3 traffic is not encrypted (AuthNoPriv).'
        Remediation = 'Anyone who can capture the traffic can read what the devices answer. Add -PrivacyProtocol and -PrivacyPassword if the devices support it.'
    }
    SNMP_SAME_DEVICE      = @{
        Message     = '{0} is another address of the device at {1}, so MIRA does not read all of its tables again.'
        Remediation = 'No action is needed. Both list each other''s address and the same MAC address. The scan has one device with the data of both.'
    }
    SNMP_STARTED          = @{
        Message     = 'The SNMP step started. Addresses: {0}. Credentials to try: {1}.'
        Remediation = 'No action is needed. Every extra credential adds a request to each address that does not answer, so use as few as possible.'
        Cases       = @{
            NextPass = @{
                Message     = 'The SNMP step goes on with pass {1}. New addresses from the ARP tables of routers: {0}.'
                Remediation = 'No action is needed. Snmp.DiscoveryPasses in mira.config.psd1 sets the highest number of passes.'
            }
        }
    }
    SNMP_TIMEOUT          = @{
        Message     = 'No SNMP response from {0} within {1} ms with the credential ''{2}''.'
        Remediation = 'Check that SNMP is enabled on the device and that UDP port {3} is reachable from this machine. A wrong SNMPv2c community looks the same, because agents drop such requests without an answer: check the community or user of the credential too.'
        Cases       = @{
            NoAnswer = @{
                Message     = 'No address answered SNMP. Addresses tried: {0}.'
                Remediation = 'Check the community or user of the credentials first: devices drop a request with a wrong SNMPv2c community without an answer. Then check that SNMP is enabled on the devices, and that no firewall blocks it. The log has an entry per address at the level Debug.'
            }
            Retried = @{
                Message = 'No SNMP response from {0} within {1} ms, in {4} attempts with the credential ''{2}''.'
            }
        }
    }
    SNMP_UNREACHABLE      = @{
        Message     = 'SNMP requests to {0} cannot be sent: {1} ({2})'
        Remediation = 'This machine has no route to the address, or its network refused the request at once. Check the routes and the firewall of this machine. MIRA does not retry this error.'
    }
    SNMP_V2C_IN_USE       = @{
        Message     = 'This scan uses SNMPv2c, which sends the community and all data without encryption.'
        Remediation = 'Anyone who can capture the traffic can read the community. Use an SNMPv3 credential with privacy and read-only access where the devices support it.'
    }
    SNMP_WALK_PARTIAL     = @{
        Message     = 'The SNMP walk of {1} on {0} stopped before its end.'
        Remediation = 'The device keeps the data of its other walks. Scan again to read the missing data.'
        Cases       = @{
            Timeout         = @{
                Message     = 'The SNMP walk of {1} on {0} got no answer within {2} ms, in {3} attempts.'
                Remediation = 'The device keeps the data of its other walks. A slow or busy device may need a higher Snmp.TimeoutMs or Snmp.Retries, or a lower Snmp.MaxRepetitions, in mira.config.psd1.'
            }
            Unreachable     = @{
                Message     = 'The SNMP walk of {1} on {0} stopped, because requests cannot be sent: {2} ({3})'
                Remediation = 'The device keeps the data of its other walks. Check the routes and the firewall of this machine.'
            }
            ErrorStatus     = @{
                Message     = 'The SNMP agent at {0} answered the walk of {1} with an error: {2}'
                Remediation = 'The device keeps the data of its other walks. The agent may not support this table, or may limit the size of its answers: a lower Snmp.MaxRepetitions in mira.config.psd1 can help.'
            }
            Malformed       = @{
                Message     = 'The SNMP walk of {1} on {0} got an answer that cannot be read: {2} ({3})'
                Remediation = 'The device keeps the data of its other walks. The SNMP agent of the device may have a fault: check for a firmware update.'
            }
            EmptyAnswer     = @{
                Message     = 'The SNMP agent at {0} answered the walk of {1} without a value, so the table may not be complete.'
                Remediation = 'The device keeps the data of its other walks. The agent may limit the size of its answers: a lower Snmp.MaxRepetitions in mira.config.psd1 can help.'
            }
            Report          = @{
                Message     = 'The SNMPv3 agent at {0} refused a request in the walk of {1} with the report {2}.'
                Remediation = 'The device keeps the data of its other walks. The SNMPv3 user may have changed on the device during the scan, or the device restarted. Scan again to read the missing data.'
            }
            EmptyReport     = @{
                Message = 'The SNMPv3 agent at {0} refused a request in the walk of {1} with a report that names no reason.'
            }
            UntrustedAnswer = @{
                Message     = 'The SNMP walk of {1} on {0} got an SNMPv3 answer that does not prove that it comes from a device that knows the credential, so MIRA does not use it.'
                Remediation = 'The device keeps the data of its other walks. Another device may be posing as it, or its SNMPv3 agent has a fault. Check which device answers at this address.'
            }
        }
    }
    STORAGE_FOLDER_UNSAFE = @{
        Message     = 'MIRA created the folder ''{0}'', but it is not private: {1}.'
        Remediation = 'Another user may have created it first. Remove it, check who can write to its parent folder, and run the command again.'
        Cases       = @{
            NotFolder  = @{
                Message = 'it is a {0}, not a folder'
            }
            OtherOwner = @{
                Message = 'it belongs to {0}'
            }
            OpenMode   = @{
                Message = 'it has mode {0} instead of 700'
            }
            ScansNotOwn = @{
                Message     = 'MIRA saves and removes no snapshots: the folder ''{0}'' is a symbolic link or belongs to another user.'
                Remediation = 'Replace it with a folder of your own, or set MIRA_HOME to a folder you own.'
            }
        }
    }
    STORAGE_ROOT_EXPOSED  = @{
        Message     = 'MIRA_HOME folder ''{0}'' is not private: {1}. Snapshots, reports and logs show your network layout, and other users who can change the folder can plant files that MIRA reads.'
        Remediation = 'MIRA does not change an existing folder: make it yours with mode 700, or set MIRA_HOME to a folder you own.'
        Cases       = @{
            LinkOtherOwner = @{
                Message = 'the symbolic link ''{0}'' belongs to {1}'
            }
            OtherOwner     = @{
                Message = 'it belongs to {0}'
            }
            OthersCanRead  = @{
                Message = 'other users can read it (mode {0})'
            }
            OthersCanWrite = @{
                Message = 'other users can write to it (mode {0})'
            }
        }
    }
    TARGET_OUT_OF_SCOPE   = @{
        Message     = 'The router {0} knows hosts outside the scope of the scan. Number of ARP entries ignored: {1}.'
        Remediation = 'This is normal: MIRA never contacts these addresses. To scan such a host, add its subnet to -Subnet or remove it from -Exclude, if you may scan it.'
    }
    VENDOR_PROFILE_INVALID = @{
        Message     = 'The vendor profile ''{0}'' is not valid: {1}'
        Remediation = 'Correct the file, or install MIRA again if you did not change it.'
        Cases       = @{
            Skipped        = @{
                Message = 'MIRA skips a vendor profile and loads the others. {0}'
            }
            SchemaUnreadable = @{
                Message     = 'The schema ''{0}'' for vendor profiles cannot be read: {1}'
                Remediation = 'It is a part of the module: check that you can read it, or install MIRA again.'
            }
            SchemaDamaged  = @{
                Message     = 'The schema ''{0}'' for vendor profiles is damaged, so MIRA cannot check the profiles.'
                Remediation = 'It is a part of the module: install MIRA again.'
            }
            NameMismatch   = @{
                Message = 'The vendor profile ''{0}'' is not valid: its name is ''{1}'', and must be the file name without .json.'
            }
            GenericIncomplete = @{
                Message = 'The vendor profile ''{0}'' is not valid: generic.json is for every device, so it has priority 0, an empty sysObjectIdPrefixes and an oids section with OIDs.'
            }
            NoPrefix       = @{
                Message = 'The vendor profile ''{0}'' is not valid: sysObjectIdPrefixes is empty, and only generic.json may match every device.'
            }
            BadOid         = @{
                Message = 'The vendor profile ''{0}'' is not valid: ''{1}'' is not an OID that SNMP can use.'
            }
            NoValueGroup   = @{
                Message = 'The vendor profile ''{0}'' is not valid: the regular expression ''{1}'' has no group named ''value''.'
            }
            SlowRegex      = @{
                Message     = 'The regular expression for the model in the vendor profile ''{0}'' took longer than {1} s on the description of a device. MIRA does not use it again until the module is imported again, so these devices get a model only from ENTITY-MIB.'
                Remediation = 'Make the expression simpler. Repeats inside repeats, such as ([a-z]{{1,90}}){{1,90}}, are slow.'
            }
        }
    }
    VENDOR_PROFILE_SELECTED = @{
        Message     = 'The device at {0} uses the vendor profile ''{1}''. Its sysObjectID is ''{2}''.'
        Remediation = 'No action is needed. A device without a profile of its own uses ''generic'', which works with standard SNMP data.'
    }
    ARGUMENT_IP_ADDRESS   = @{
        Message     = '''{0}'' is not an IPv4 address.'
        Remediation = 'Use an address such as 10.0.0.5.'
    }
    ARGUMENT_SCAN_ID      = @{
        Message     = '''{0}'' is not a scan id such as 20261124T101500Z-1a2b3c4d.'
        Remediation = 'Use an id that Get-MiraScan shows.'
    }
    ARGUMENT_SNMP_COMMUNITY = @{
        Message     = 'The community is empty.'
        Remediation = 'Give the read-only community that is set on the devices.'
    }
    ARGUMENT_SNMP_PASSWORD = @{
        Message     = 'The password is too short: an SNMPv3 password has at least {0} characters.'
        Remediation = 'Give the password that is set for this user on the devices.'
    }
    ARGUMENT_SNMP_PRIVACY = @{
        Message     = '-PrivacyProtocol and -PrivacyPassword go together, and {0} is missing.'
        Remediation = 'Give both to encrypt the traffic, or leave out both to use SNMPv3 without encryption.'
    }
    ARGUMENT_SUBNET       = @{
        Message     = '''{0}'' is not an IPv4 subnet or address.'
        Remediation = 'Use CIDR notation such as 10.0.0.0/24, or a single address such as 10.0.0.5.'
        Cases       = @{
            NotNetworkAddress = @{
                Message     = '''{0}'' is not a network address.'
                Remediation = 'Use {1} for the whole subnet or {2} for the single address.'
            }
            NotDeviceAddress  = @{
                Message     = '''{0}'' holds addresses from 224.0.0.0 up, which are multicast, reserved or broadcast addresses and belong to no single device.'
                Remediation = 'Use the subnet of your devices, such as 10.0.0.0/24, or a single address such as 10.0.0.5.'
            }
        }
    }
    TEXT_UNIX_OWNER       = @{
        Message = 'user {0} (uid {1})'
        Cases   = @{
            UidOnly = @{
                Message = 'uid {0}'
            }
        }
    }
    TEXT_ACTION_CREATE_DIRECTORY = @{
        Message = 'Create directory'
    }
    TEXT_ACTION_REMOVE_LOG_FOLDER = @{
        Message = 'Remove old log folder'
    }
    TEXT_ACTION_REMOVE_SNAPSHOT = @{
        Message = 'Remove snapshot'
    }
    TEXT_PROGRESS_ICMP    = @{
        Message = 'ICMP sweep'
    }
    TEXT_PROGRESS_SNMP_PROBE = @{
        Message = 'SNMP probe'
    }
    TEXT_PROGRESS_SNMP_WALK = @{
        Message = 'Reading SNMP devices'
    }
}
