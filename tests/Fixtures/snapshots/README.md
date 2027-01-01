# Snapshot fixtures

`snapshot.v1.json` is a golden file (plan §7.3): the exact text that the JSON storage backend writes for the snapshot of `New-MiraTestSnapshot`. It has a device of every kind, and a contact with characters that are easily damaged, such as a right-to-left override. All data is made up, with lab addresses and documentation MAC addresses.

`tests/Unit/Storage/Json.Tests.ps1` compares the file with what MIRA saves. It fails when the stored format changes. After a deliberate change, write the file again and check the diff:

```bash
pwsh -NoProfile -File ./tests/Helpers/Export-MiraSnapshotFixture.ps1
```

Never edit the file by hand.

`snapshot.v0.json` is written by hand. No MIRA version ever wrote schema version 0: the tests of the migration need a file that is older than version 1 (plan §5.8). It differs from version 1 in two ways: a device has `Ip` in place of `PrimaryIp`, and there is no `Links`. The migration for it exists only in the tests.
