# Security policy

## Report a vulnerability

Please don't open a public issue or pull request for a security problem. Report it privately through GitHub:
[**Report a vulnerability**](https://github.com/copey02/bloodkit/security/advisories/new).

Include what you can of the following:

- The BloodKit version or commit (`./bin/bk version`), macOS or iOS version, and Xcode version
- Steps or a small app that reproduces the problem
- What an attacker could do with it

We'll discuss the report and any fix with you in the private advisory, and credit you when it is published unless you'd
rather not be named.

## Supported versions

BloodKit is pre-1.0. Security fixes go into `main` and the next release; older releases don't get backports. Generated
apps carry their own copy of BloodKit, so they need to update that copy to get a fix.

## Scope

This policy covers the code in this repository, including the CLI and build scripts. Report problems in the Blood
compiler to the [Blood project](https://github.com/anomalyco/blood), and problems in Apple's frameworks to Apple.
