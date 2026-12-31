# Published installation fixtures

These are synthetic mobile installations. Each JSON file records the source
commit, version, build, and platform simulated when it is opened. The secure
store and private files were written in memory by that revision's
`FamilyStore` and `PinVault`. The test harness provides the synthetic PIN.
None of the values came from a device or a service.

The sources are the matching local release tags, with two exceptions.
1.0.10+53 uses the Play release commit `ae517f79` and 1.0.18+65 uses the
App Store release commit `f7154a1f`. The latter was published only on iOS.

The corpus includes a family at the installation root, legacy joins saved in
a namespace from 1.0.16 to 1.0.19, and a published family index in 1.1.0.
The documents include a surprise, a previous delivery with a zero price,
an occasion budget and a deleted gift. Since 1.0.7 they also include a
visible wish, a private plan and deleted records in both collections.

`../published_installations_test.dart` specifies the expected data directly,
reopens each installation twice after an edit, then exchanges changes with a
second phone through the in-memory service.
