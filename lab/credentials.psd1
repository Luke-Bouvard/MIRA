# The credentials of the lab (plan sections 7.2 and 7.6). Never put a real one here: snmpsim gets them as
# command line arguments and file names, which other users of this machine can see. Every password and
# community starts with MIRA-CANARY-, so that the tests can search for a leak.
#
# A topology file names no credential. It says per SNMP version whether a device accepts 'scan', the
# credential that a scan of the lab uses, or 'other', one that the scan does not have. The names of the
# protocols are those of New-MiraSnmpCredential.
@{
    scan  = @{
        v3  = @{
            Name            = 'lab-v3'
            UserName        = 'mira-lab'
            AuthProtocol    = 'SHA256'
            AuthPassword    = 'MIRA-CANARY-lab-v3-auth'
            PrivacyProtocol = 'AES128'
            PrivacyPassword = 'MIRA-CANARY-lab-v3-privacy'
        }
        v2c = @{
            Name      = 'lab-v2c'
            Community = 'MIRA-CANARY-lab-community'
        }
    }
    other = @{
        # The same user with another password, so the device answers the scan with "wrong digest".
        v3  = @{
            Name            = 'lab-v3-other'
            UserName        = 'mira-lab'
            AuthProtocol    = 'SHA256'
            AuthPassword    = 'MIRA-CANARY-lab-v3-other-auth'
            PrivacyProtocol = 'AES128'
            PrivacyPassword = 'MIRA-CANARY-lab-v3-privacy'
        }
        v2c = @{
            Name      = 'lab-v2c-other'
            Community = 'MIRA-CANARY-lab-other-community'
        }
    }
}
