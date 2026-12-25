# Optional preflight for the opt-in backport, using the real kernel toolchain
# and configuration without building every unrelated driver first.
{ kernel }:
kernel.overrideAttrs (_: {
  name = "linux-${kernel.version}-tpm-hibernation-compile-check";
  # The kernel builder unpacks the source into $dev/lib/modules.
  outputs = [ "out" "dev" ];
  outputChecks = {};
  # The kernel builder configures in $buildRoot (make O=). Kernel buildFlags
  # contains bzImage; passing it here would build the full kernel instead of
  # checking just the affected subsystems.
  buildPhase = ''
    runHook preBuild
    for option in EFI EFI_STUB HIBERNATION HIBERNATION_TPM_SIGNATURE \
      TCG_TPM TCG_TPM2_HMAC TCG_TPM_KERNEL_NVINDEX TCG_TPM2_KERNEL_KEY \
      KERNEL_TPM_SECURITY KEXEC_SIG_FORCE MODULE_SIG_FORCE \
      LOCK_DOWN_KERNEL_FORCE_INTEGRITY; do
      grep -Fx "CONFIG_$option=y" "$buildRoot/.config"
    done
    grep -Fx '# CONFIG_TPM_HIBERNATE_INSECURE is not set' "$buildRoot/.config"
    make "''${makeFlags[@]}" -j "$NIX_BUILD_CORES" \
      arch/x86/power/ drivers/char/tpm/ drivers/firmware/efi/ kernel/power/
    runHook postBuild
  '';
  preInstall = "";
  installPhase = ''
    mkdir -p "$out"
    cp "$buildRoot/.config" "$out/config"
    mkdir -p "$dev"
    (cd "$buildRoot" && find arch/x86/power drivers/char/tpm drivers/firmware/efi kernel/power -name '*.o' -type f | sort) > "$out/compiled-objects"
    test -s "$out/compiled-objects"
    grep -Fx arch/x86/power/hibernate_asm_64.o "$out/compiled-objects"
  '';
  postInstall = "";
  preFixup = "";
  dontFixup = true;
})
