{ pkgs, source, runtimePkgs ? pkgs, kernelPackages ? pkgs.linuxPackages
, zfsUserspace ? (import ./lean-userspace.nix { pkgs = runtimePkgs; }).zfs
, testProfile ? false, profile ? "portable", hardwareManifest ? null
, extraModules ? [], forcedModules ? [], loaderConfig ? null
, extraModulePackages ? (_: []), moduleOptions ? {}, hostId ? null
, kernelPolicy ? "validate", kernelTrustedCertificates ? []
, targetAuthorities ? [], imaCertificate ? null
, tpmProvider ? pkgs.systemd
, initramfsCompression ? "zstd", rustProfile ? {}, microcodeInitrd ? null
, udevPackage ? (import ./lean-userspace.nix { pkgs = runtimePkgs; }).udev }:
let
  lib = pkgs.lib;
  rawConfig = if loaderConfig == null then builtins.fromJSON (builtins.readFile
    (source + (if testProfile then "/config/test.json" else "/config/default.json")))
    else loaderConfig;
  security = rawConfig.security or {};
  enforced = (security.mode or "off") == "enforce";
  tpmConfig = security.tpm or {};
  tpmEnabled = (tpmConfig.policy or "off") != "off";
  persistentDiagnostics = (rawConfig.diagnostics.esp_partuuid or null) != null;
  resumeDevice = rawConfig.resume.device or null;
  luksResume = resumeDevice != null && (resumeDevice.type or null) == "luks2";
  protectedResume = enforced && (resumeDevice != null || (rawConfig.resume.swap_partuuid or null) != null);
  publicInput = path:
    let content = builtins.readFile path;
    in assert lib.assertMsg (builtins.stringLength content <= 65536 && !(lib.hasInfix "PRIVATE KEY" content))
      "Trust inputs must be bounded public certificates/keys, never private keys";
    path;
  publicImaCertificate = if imaCertificate == null then null else publicInput imaCertificate;
  selectedKernelPackages = if enforced && kernelPolicy == "configure" then
    import ./security-kernel.nix { inherit pkgs kernelPackages;
      trustedCertificates = map publicInput kernelTrustedCertificates;
      hibernationTpmSignature = protectedResume; }
    else kernelPackages;
  authorities = lib.imap0 (index: certificate: {
    name = "authority-${toString index}.pem"; certificate = publicInput certificate;
  }) targetAuthorities;
  trustedConfig = rawConfig // lib.optionalAttrs (enforced || targetAuthorities != [] || imaCertificate != null) {
    security = security // {
      target_authorities = map (authority: "/etc/zbm-rs/trust/${authority.name}") authorities;
      ima_certificate = if imaCertificate == null then null else "/etc/zbm-rs/trust/ima.der";
    };
  };
  hardware = if hardwareManifest == null then {} else builtins.fromJSON (builtins.readFile hardwareManifest);
  portable = [ "nvme" "ahci" "sd_mod" "usb_storage" "uas" "usbhid" "hid_generic"
    "xhci_pci" "ehci_pci" "atkbd" "i8042" "virtio_pci" "virtio_blk" "virtio_scsi" "virtio_gpu" ];
  roots = lib.unique ([ "zfs" "battery" "ac" ] ++ (if profile == "portable" then portable else hardware.modules or [])
    ++ extraModules ++ forcedModules ++ lib.optionals testProfile [ "e1000" ]
    ++ lib.optionals tpmEnabled [ "tpm_crb" "tpm_tis" ]
    # Resolve the kernel's crypto API alias: 7.2 renamed aes_generic to aes.
    # This retains software AES and the available accelerated implementations.
    ++ lib.optionals luksResume [ "dm_mod" "dm_crypt" "cbc" "xts" "crypto-aes" ]
    ++ lib.optionals persistentDiagnostics [ "vfat" "nls_cp437" "nls_iso8859_1" ]);
  kernel = selectedKernelPackages.kernel;
  zfsModule = builtins.getAttr zfsUserspace.kernelModuleAttribute selectedKernelPackages;
  kernelCheck = pkgs.runCommand "zbm-loader-security-capabilities" {
    nativeBuildInputs = [ pkgs.uv pkgs.python3 ];
  } ''
    export UV_CACHE_DIR="$TMPDIR/uv-cache"
    uv run --offline --no-project --python ${pkgs.python3}/bin/python \
      ${source}/nix/check-security-kernel.py ${kernel.configfile} \
      ${lib.optionalString protectedResume "--protected-hibernation"} > $out
  '';
  imaPolicy = pkgs.writeText "zbm-ima-policy" ''
    appraise func=KEXEC_INITRAMFS_CHECK appraise_type=imasig
  '';
  moduleTree = pkgs.aggregateModules ([ kernel.modules zfsModule ] ++ extraModulePackages selectedKernelPackages);
  modules = pkgs.makeModulesClosure {
    kernel = moduleTree;
    firmware = pkgs.linux-firmware;
    rootModules = roots;
    allowMissing = false;
    extraFirmwarePaths = hardware.firmwarePaths or [];
  };
  rawConfigJson = pkgs.writeText "zbm-rs-config-input.json" (builtins.toJSON trustedConfig);
  # Validation is an image dependency, never an input to compiling the validator.
  configJson = pkgs.runCommand "zbm-rs-config.json" {} ''
    ${binary}/bin/zbm-rs --validate-config ${rawConfigJson} > $out
  '';
  rustSource = lib.cleanSourceWith {
    src = source;
    filter = path: type:
      let relative = lib.removePrefix (toString source + "/") path;
      in path == toString source || relative == "config" || relative == "config/test.json"
        || lib.any (name: relative == name || lib.hasPrefix (name + "/") relative) [ "Cargo.toml" "Cargo.lock" "crates" "xtask" ];
  };
  binary = runtimePkgs.rustPlatform.buildRustPackage {
    ZBM_RS_BUILD_POLICY = builtins.toJSON {
      security_mode = if enforced then "enforce" else "off";
      diagnostic_esp_partuuid = rawConfig.diagnostics.esp_partuuid or null;
      continuous_diagnostics = rawConfig.diagnostics.continuous or false;
    };
    pname = "zbm-rs";
    version = "0.1.0";
    src = rustSource;
    cargoLock.lockFile = rustSource + "/Cargo.lock";
    nativeBuildInputs = [ runtimePkgs.pkg-config ];
    # Nixpkgs makes zstd-sys link the system library instead of its bundled copy.
    buildInputs = [ runtimePkgs.openssl runtimePkgs.zstd ];
    cargoBuildFlags = [ "-p" "zbm-rs" ];
    cargoTestFlags = [ "-p" "zbm-rs" "-p" "zbm-core" ];
    buildFeatures = lib.optional testProfile "vm-test";
    dontStrip = (rustProfile.strip or "symbols") == "none";
    env = lib.optionalAttrs (rustProfile ? optLevel) { CARGO_PROFILE_RELEASE_OPT_LEVEL = toString rustProfile.optLevel; }
      // lib.optionalAttrs (rustProfile ? lto) { CARGO_PROFILE_RELEASE_LTO = rustProfile.lto; }
      // lib.optionalAttrs (rustProfile ? codegenUnits) { CARGO_PROFILE_RELEASE_CODEGEN_UNITS = toString rustProfile.codegenUnits; }
      // lib.optionalAttrs (rustProfile ? debug) { CARGO_PROFILE_RELEASE_DEBUG = toString rustProfile.debug; }
      // lib.optionalAttrs (rustProfile ? strip) { CARGO_PROFILE_RELEASE_STRIP = rustProfile.strip; }
      # Share the musl already needed by C tools instead of embedding another copy.
      // lib.optionalAttrs (runtimeLibc == "musl") { RUSTFLAGS = "-C target-feature=-crt-static"; };
  };
  udevDaemon = if (udevPackage.pname or "") == "eudev" then "${udevPackage}/bin/udevd"
    else "${udevPackage}/lib/systemd/systemd-udevd";
  udevRules = if (udevPackage.pname or "") == "eudev" then "${udevPackage}/var/lib/udev/rules.d"
    else "${udevPackage}/lib/udev/rules.d";
  tools = [
    { source = "${binary}/bin/zbm-rs"; target = "/bin/zbm-rs"; }
    { source = "${runtimePkgs.busybox}/bin/busybox"; link = "/bin/busybox"; }
    { source = "${runtimePkgs.kmod}/bin/modprobe"; link = "/usr/bin/modprobe"; }
    # Kernel crypto requests use the default /sbin/modprobe helper, including
    # CBC(AES) required while the encrypted-keys dependency of dm-crypt loads.
    { source = "${runtimePkgs.kmod}/bin/modprobe"; link = "/usr/sbin/modprobe"; }
    { source = "${zfsUserspace}/bin/zfs"; link = "/usr/bin/zfs"; }
    { source = "${zfsUserspace}/bin/zpool"; link = "/usr/bin/zpool"; }
    { source = "${zfsUserspace}/bin/mount.zfs"; link = "/usr/sbin/mount.zfs"; }
    { source = "${udevDaemon}"; link = "/usr/lib/systemd/systemd-udevd"; }
    { source = "${udevPackage}/bin/udevadm"; link = "/usr/bin/udevadm"; }
    { source = "${udevPackage}/lib/udev/ata_id"; link = "/usr/lib/udev/ata_id"; }
    { source = "${udevPackage}/lib/udev/scsi_id"; link = "/usr/lib/udev/scsi_id"; }
    { source = "${lib.getLib runtimePkgs.kmod}/lib/libkmod.so.2"; link = "/usr/lib/libkmod.so.2"; }
    { source = "${lib.getLib runtimePkgs.util-linux}/lib/libblkid.so.1"; link = "/usr/lib/libblkid.so.1"; }
  ] ++ lib.optionals luksResume [
    { source = "${lib.getBin runtimePkgs.cryptsetup}/bin/cryptsetup"; link = "/usr/bin/cryptsetup"; }
    { source = "${lib.getBin runtimePkgs.lvm2}/bin/dmsetup"; link = "/usr/bin/dmsetup"; }
  ] ++ lib.optionals (luksResume && testProfile) [
    { source = "${lib.getBin runtimePkgs.gptfdisk}/bin/sgdisk"; link = "/usr/bin/sgdisk"; }
  ] ++ lib.optionals testProfile [
    { source = "${runtimePkgs.openssh}/bin/sshd"; link = "/usr/bin/sshd"; }
    { source = "${runtimePkgs.openssh}/bin/ssh-keygen"; link = "/usr/bin/ssh-keygen"; }
    { source = "${runtimePkgs.openssh}/libexec/sshd-session"; }
    { source = "${runtimePkgs.openssh}/libexec/sshd-auth"; }
  ] ++ lib.optionals tpmEnabled [
    { source = "${tpmProvider}/lib/systemd/systemd-pcrextend"; target = "/usr/lib/systemd/systemd-pcrextend"; }
    # systemd loads TSS libraries dynamically; DT_NEEDED scanning alone misses them.
    { source = "${lib.getLib pkgs.tpm2-tss}/lib/libtss2-esys.so.0"; link = "/usr/lib/libtss2-esys.so.0"; }
    { source = "${lib.getLib pkgs.tpm2-tss}/lib/libtss2-mu.so.0"; link = "/usr/lib/libtss2-mu.so.0"; }
    { source = "${lib.getLib pkgs.tpm2-tss}/lib/libtss2-rc.so.0"; link = "/usr/lib/libtss2-rc.so.0"; }
    { source = "${lib.getLib pkgs.tpm2-tss}/lib/libtss2-tcti-device.so.0"; link = "/usr/lib/libtss2-tcti-device.so.0"; }
    { source = "${lib.getLib pkgs.tpm2-tss}/lib/libtss2-tctildr.so.0"; link = "/usr/lib/libtss2-tctildr.so.0"; }
    { source = "${lib.getLib pkgs.openssl}/lib/libcrypto.so.3"; link = "/usr/lib/libcrypto.so.3"; }
  ] ++ lib.optionals (testProfile && tpmEnabled) [
    # Read-only NV/persistent handle observations belong to the VM test transport.
    # Stage the ELF, not its Nix shell wrapper; dispatch uses argv[0].
    { source = "${pkgs.tpm2-tools}/bin/.tpm2-wrapped"; target = "/usr/bin/tpm2_getcap"; }
  ];
  setup = pkgs.writeText "setup.sh" (lib.replaceStrings
    [ "# NIX_FORCED_MODULES" ]
    [ ((lib.concatMapStringsSep "\n" (name: "/usr/bin/modprobe " + lib.escapeShellArg name + " || exit 1") (lib.remove "zfs" (forcedModules ++ lib.optionals luksResume [ "dm_mod" "dm_crypt" ])))
      + lib.optionalString persistentDiagnostics "\n/usr/bin/modprobe -a vfat nls_cp437 nls_iso8859_1 || true") ]
    (builtins.readFile (source + "/boot/setup.sh")));
  runtimeLibc = runtimePkgs.stdenv.hostPlatform.libc;
  runtime = pkgs.runCommand "zbm-runtime-${profile}" {
    nativeBuildInputs = [ pkgs.uv pkgs.python3 pkgs.patchelf pkgs.cpio pkgs.openssh pkgs.openssl ];
  } ''
    export UV_CACHE_DIR="$TMPDIR/uv-cache"
    mkdir -p root/{bin,usr/bin,usr/lib,usr/sbin,etc/zbm-rs,root,proc,sys,dev,run,tmp,var/empty,usr/share/empty.sshd}
    uv run --offline --no-project --python ${pkgs.python3}/bin/python ${source}/nix/stage-runtime.py root ${pkgs.writeText "tools.json" (builtins.toJSON tools)} ${runtimeLibc}
    ln -s /bin/zbm-rs root/init
    ln -s ${runtimePkgs.busybox}/bin/busybox root/bin/sh
    ln -s usr/lib root/lib
    ln -s usr/sbin root/sbin
    cp -r ${modules}/lib/. root/usr/lib/
    cp ${setup} root/etc/zbm-rs/setup.sh
    ${lib.optionalString (rawConfig.diagnostics.continuous or false) ''
      cp ${pkgs.writeText "zbm-build-info.json" (builtins.toJSON {
        source = toString source; binary = toString binary;
        kernel = kernel.modDirVersion; profile = profile;
        microcode_initrd = if microcodeInitrd == null then null else toString microcodeInitrd;
      })} root/etc/zbm-rs/build-info.json
    ''}
    ${lib.optionalString (hostId != null) ''
      uv run --offline --no-project --python ${pkgs.python3}/bin/python python -c \
        'import pathlib, struct; pathlib.Path("root/etc/hostid").write_bytes(struct.pack("<I", int("${hostId}", 16)))'
    ''}
    ${lib.optionalString (moduleOptions != {}) ''
      mkdir -p root/etc/modprobe.d
      cp ${pkgs.writeText "zbm-module-options.conf" (lib.concatStringsSep "\n"
        (lib.mapAttrsToList (name: options:
          assert lib.assertMsg (builtins.match "[a-zA-Z0-9_-]+" name != null && builtins.match "[^\n\r]*" options != null)
            "Module options require a module name and a single line";
          "options ${name} ${options}") moduleOptions) + "\n")} root/etc/modprobe.d/zbm-rs.conf
    ''}
    ${lib.optionalString tpmEnabled ''
      printf 'ID=zbm-rs\n' > root/etc/initrd-release
    ''}
    install -Dm444 ${configJson} root${configJson}
    ln -s ${configJson} root/etc/zbm-rs/config.json
    ${lib.optionalString enforced ''
      install -Dm444 ${kernelCheck} root/etc/zbm-rs/kernel-capabilities.json
      install -Dm444 ${imaPolicy} root/etc/zbm-rs/security/ima-policy
    ''}
    ${lib.concatMapStringsSep "\n" (authority: ''
      mkdir -p root/etc/zbm-rs/trust
      openssl x509 -in ${lib.escapeShellArg "${authority.certificate}"} \
        -out root/etc/zbm-rs/trust/${authority.name}
    '') authorities}
    ${lib.optionalString (imaCertificate != null) ''
      uv run --offline --no-project --python ${pkgs.python3}/bin/python \
        ${source}/nix/check-certificate.py ${lib.escapeShellArg "${publicImaCertificate}"}
      mkdir -p root/etc/zbm-rs/trust
      openssl x509 -in ${lib.escapeShellArg "${publicImaCertificate}"} -outform DER \
        -out root/etc/zbm-rs/trust/ima.der
    ''}
    printf 'root:x:0:0:root:/root:/bin/sh\nsshd:x:74:74:sshd:/var/empty:/bin/false\nnobody:x:65534:65534:nobody:/:/bin/false\n' > root/etc/passwd
    printf 'root::0:0:99999:7:::\nsshd:!:0:0:99999:7:::\n' > root/etc/shadow
    printf 'root:x:0:\nsshd:x:74:\nnobody:x:65534:\n' > root/etc/group
    mkdir -p root/usr/lib/udev/rules.d
    # eudev's vendor rules path is compiled against its original Nix prefix.
    # This common path is searched by both eudev and systemd-udevd.
    mkdir -p root/etc/udev
    ln -s /usr/lib/udev/rules.d root/etc/udev/rules.d
    cp ${udevRules}/{60-persistent-storage,80-drivers}.rules root/usr/lib/udev/rules.d/
    substituteInPlace root/usr/lib/udev/rules.d/60-persistent-storage.rules \
      --replace-quiet '${udevPackage}/lib/udev' '/usr/lib/udev'
    ${lib.optionalString luksResume ''
      # Complete libdevmapper cookies and create mapper links. Do not include
      # LVM activation rules: discovering a device must not activate volumes.
      cp ${runtimePkgs.lvm2}/lib/udev/rules.d/{10-dm,13-dm-disk,95-dm-notify}.rules root/usr/lib/udev/rules.d/
      substituteInPlace root/usr/lib/udev/rules.d/{10-dm,95-dm-notify}.rules \
        --replace-fail '${lib.getBin runtimePkgs.lvm2}/bin/dmsetup' '/usr/bin/dmsetup'
    ''}
    ${lib.optionalString testProfile ''
      mkdir -p root/etc/ssh root/root/.ssh
      ssh-keygen -q -t ed25519 -N "" -C zbm-disposable-test -f client-key
      cp client-key.pub root/root/.ssh/authorized_keys
      chmod 700 root/root/.ssh
      chmod 600 root/root/.ssh/authorized_keys
      cp ${source}/boot/sshd_config root/etc/ssh/sshd_config
      touch root/etc/zbm-test-ssh
    ''}
    mkdir -p $out
    cp runtime-audit.json $out/runtime-audit.json
    (cd root; find . -exec touch -h -d '@1' {} +; find . -print0 | LC_ALL=C sort -z | cpio --null --quiet -o -H newc --owner=0:0 --reproducible) > $out/root.cpio
    ${lib.optionalString testProfile "cp client-key $out/id_ed25519"}
  '';
  initramfs = pkgs.runCommand "zbm-initramfs-${profile}" { nativeBuildInputs = [ pkgs.gzip pkgs.xz pkgs.zstd ]; } ''
    mkdir -p $out
    ${if initramfsCompression == "gzip" then "gzip -n -9"
      else if initramfsCompression == "xz" then "xz --check=crc32 -6"
      else "zstd -q -T1 -19"} < ${runtime}/root.cpio > $out/initramfs.img
  '';
  osRelease = pkgs.writeText "zbm-os-release" "ID=zbm-rs\nNAME=zbm-rs\nVERSION_ID=0.1.0\n";
  cmdline = lib.optionalString testProfile "console=ttyS0,115200 "
    + "console=tty0 loglevel=3 panic=${if enforced then "0" else "-1"}"
    + lib.optionalString ((rawConfig.resume.role or "resume") == "cancel-only") " nohibernate"
    + lib.optionalString (rawConfig.diagnostics.continuous or false)
      " log_buf_len=4M printk.time=1 efi_pstore.pstore_disable=0 panic_print=67"
    + lib.optionalString (hostId != null) " spl.spl_hostid=0x${hostId}";
  image = pkgs.runCommand "zbm-rs-efi-${profile}${lib.optionalString testProfile "-test"}" {
    nativeBuildInputs = [ pkgs.systemdUkify pkgs.python3 pkgs.uv ];
    passthru = { inherit binary kernel zfsModule zfsUserspace udevPackage modules initramfs configJson runtime runtimeLibc cmdline; inherit sizeCheck kernelCheck; };
  } ''
    export UV_CACHE_DIR="$TMPDIR/uv-cache"
    mkdir -p $out/esp/EFI/BOOT
    cp ${kernel}/bzImage $out/vmlinuz
    cp ${initramfs}/initramfs.img $out/initramfs.img
    ${lib.optionalString (microcodeInitrd != null) ''
      cp ${microcodeInitrd} $out/microcode.cpio
    ''}
    cp ${runtime}/runtime-audit.json $out/runtime-audit.json
    cp ${configJson} $out/loader-config.json
    ${binary}/bin/zbm-rs --resume-capabilities > $out/resume-capabilities.json
    ${lib.optionalString enforced ''
      cp ${runtime}/root.cpio $out/root.cpio
      cp ${kernel.configfile} $out/kernel.config
      cp ${kernelCheck} $out/kernel-capabilities.json
      cp ${imaPolicy} $out/ima-policy
      cp ${pkgs.systemd}/lib/systemd/boot/efi/linuxx64.efi.stub $out/stub.efi
      cp ${osRelease} $out/os-release
    ''}
    echo ${lib.escapeShellArg cmdline} > $out/cmdline
    ukify build --linux $out/vmlinuz --initrd $out/initramfs.img \
      ${lib.optionalString (microcodeInitrd != null) "--microcode $out/microcode.cpio"} \
      --uname ${lib.escapeShellArg kernel.modDirVersion} --cmdline @${pkgs.writeText "cmdline" cmdline} \
      --os-release @${osRelease} --stub ${pkgs.systemd}/lib/systemd/boot/efi/linuxx64.efi.stub \
      --output $out/esp/EFI/BOOT/BOOTX64.EFI
    ${lib.optionalString testProfile "cp ${runtime}/id_ed25519 $out/id_ed25519"}
    uv run --offline --no-project --python ${pkgs.python3}/bin/python ${source}/nix/image-metadata.py \
      $out ${lib.escapeShellArg kernel.modDirVersion} ${lib.escapeShellArg zfsModule.version} \
      ${if testProfile then "yes" else "no"} ${lib.escapeShellArg profile} ${source}/nix/image-size-policy.json ${initramfsCompression} ${if protectedResume then "yes" else "no"}
  '';
  sizeCheck = pkgs.runCommand "zbm-image-size-check" {} ''
    test -s ${image}/sizes.json
    cp ${image}/sizes.json $out
  '';
in
assert lib.assertMsg (builtins.elem initramfsCompression [ "gzip" "xz" "zstd" ]) "Unknown initramfs compressor";
assert lib.assertMsg (builtins.elem profile [ "portable" "host-only" ]) "Unknown image profile";
assert lib.assertMsg (hostId == null || (builtins.isString hostId && builtins.match "[0-9a-fA-F]{8}" hostId != null && hostId != "00000000"))
  "hostId must be null or eight hexadecimal digits identifying this ZFS host";
assert lib.assertMsg (builtins.elem kernelPolicy [ "validate" "configure" ]) "Unknown loader kernel policy";
assert lib.assertMsg (!protectedResume || ((kernel.zbmProtectedHibernation.recordProtocol or null) == 2
  && (kernel.zbmProtectedHibernation.backend or null) == "linux-tpm-signature-v2"
  && (kernel.zbmProtectedHibernation.contextHandoffProtocol or null) == 1))
  "Enforced native resume requires the approved TPM kernel with authenticated context handoff.";
assert lib.assertMsg (!enforced || (targetAuthorities != [] && imaCertificate != null)) "Enforced image needs public authorization and IMA certificates";
assert lib.assertMsg (!tpmEnabled || runtimeLibc == "glibc") "Current TPM provider requires the glibc userspace profile";
assert lib.assertMsg (profile != "host-only" || hardwareManifest != null || extraModules != [] || forcedModules != []) "Host-only requires an explicit manifest or NixOS module lists";
assert lib.assertMsg (zfsModule.kernel.modDirVersion == kernel.modDirVersion) "ZFS kernel module ABI mismatch";
assert lib.assertMsg (zfsModule.version == zfsUserspace.version) "ZFS kernel and userspace version mismatch";
image
