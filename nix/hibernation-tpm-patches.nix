# Linux 7.3: the TPM hibernation RFC and four compatibility fixes. 7.3 already
# contains the TPM header and tpm_buf prerequisites the 7.2 backport carried.
# Experimental and opt-in; see patches/hibernation-tpm-7.3/README.md.
# Isolate each public patch from the surrounding flake path. A loader/UI/doc
# update must not rebuild the unchanged kernel or invalidate signed modules.
map (entry: entry // {
  patch = builtins.path { path = entry.patch; name = entry.name + ".patch"; };
}) [
  { name = "0008-tpm-define-a-kernel-owned-tpm-nv-index-that-can-t-be-modified-by-userland"; patch = ./patches/hibernation-tpm-7.3/0008-tpm-define-a-kernel-owned-tpm-nv-index-that-can-t-be-modified-by-userland.patch; }
  { name = "0009-efi-add-a-mechanism-to-modify-tpm-state-depending-on-kernel-security-features"; patch = ./patches/hibernation-tpm-7.3/0009-efi-add-a-mechanism-to-modify-tpm-state-depending-on-kernel-security-features.patch; }
  { name = "0010-tpm-allow-tpm2-start-auth-session-to-start-an-audit-session"; patch = ./patches/hibernation-tpm-7.3/0010-tpm-allow-tpm2-start-auth-session-to-start-an-audit-session.patch; }
  { name = "0011-tpm-log-commands-executed-in-an-audit-session"; patch = ./patches/hibernation-tpm-7.3/0011-tpm-log-commands-executed-in-an-audit-session.patch; }
  { name = "0012-tpm-add-a-kernel-attestation-key-and-signed-audit-digest-retrieval"; patch = ./patches/hibernation-tpm-7.3/0012-tpm-add-a-kernel-attestation-key-and-signed-audit-digest-retrieval.patch; }
  { name = "0013-tpm-use-tpm2-nv-readpublic-to-read-nv-index-names"; patch = ./patches/hibernation-tpm-7.3/0013-tpm-use-tpm2-nv-readpublic-to-read-nv-index-names.patch; }
  { name = "0014-tpm-add-in-kernel-support-for-reading-nv-indices"; patch = ./patches/hibernation-tpm-7.3/0014-tpm-add-in-kernel-support-for-reading-nv-indices.patch; }
  { name = "0015-tpm-add-nv-define-undefine-and-write-helpers"; patch = ./patches/hibernation-tpm-7.3/0015-tpm-add-nv-define-undefine-and-write-helpers.patch; }
  { name = "0016-tpm-provision-the-kernel-nv-index-at-registration"; patch = ./patches/hibernation-tpm-7.3/0016-tpm-provision-the-kernel-nv-index-at-registration.patch; }
  { name = "0017-tpm-move-the-bounds-checked-response-reader-to-a-header"; patch = ./patches/hibernation-tpm-7.3/0017-tpm-move-the-bounds-checked-response-reader-to-a-header.patch; }
  { name = "0018-tpm-add-kernel-signing-key-creation-with-audited-provenance"; patch = ./patches/hibernation-tpm-7.3/0018-tpm-add-kernel-signing-key-creation-with-audited-provenance.patch; }
  { name = "0019-tpm-add-signing-with-the-kernel-signing-key"; patch = ./patches/hibernation-tpm-7.3/0019-tpm-add-signing-with-the-kernel-signing-key.patch; }
  { name = "0020-tpm-add-verification-of-kernel-signing-key-provenance"; patch = ./patches/hibernation-tpm-7.3/0020-tpm-add-verification-of-kernel-signing-key-provenance.patch; }
  { name = "0021-pm-hibernate-add-image-digest-and-signature-page-infrastructure"; patch = ./patches/hibernation-tpm-7.3/0021-pm-hibernate-add-image-digest-and-signature-page-infrastructure.patch; }
  { name = "0022-pm-hibernate-sign-and-verify-images-with-a-kernel-generated-tpm-key"; patch = ./patches/hibernation-tpm-7.3/0022-pm-hibernate-sign-and-verify-images-with-a-kernel-generated-tpm-key.patch; }
  { name = "0023-pm-hibernate-refuse-to-verify-images-with-a-virtual-tpm"; patch = ./patches/hibernation-tpm-7.3/0023-pm-hibernate-refuse-to-verify-images-with-a-virtual-tpm.patch; }
  { name = "0024-pm-hibernate-allow-hibernation-under-lockdown-with-signed-images"; patch = ./patches/hibernation-tpm-7.3/0024-pm-hibernate-allow-hibernation-under-lockdown-with-signed-images.patch; }
  { name = "0026-efi-preserve-initrd-table-across-kexec"; patch = ./patches/hibernation-tpm-7.3/0026-efi-preserve-initrd-table-across-kexec.patch; }
  { name = "0027-efi-x86-preserve-hibernation-memory-topology"; patch = ./patches/hibernation-tpm-7.3/0027-efi-x86-preserve-hibernation-memory-topology.patch; }
  { name = "0028-tpm-preserve-authenticated-context-across-resume"; patch = ./patches/hibernation-tpm-7.3/0028-tpm-preserve-authenticated-context-across-resume.patch; }
  { name = "0029-x86-carry-tpm-handoff-across-restore"; patch = ./patches/hibernation-tpm-7.3/0029-x86-carry-tpm-handoff-across-restore.patch; }
]
