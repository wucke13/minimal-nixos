# SPDX-FileCopyrightText: 2025-2026 wucke13
#
# SPDX-License-Identifier: Apache-2.0
{
  stdenv,
  replaceVars,

  cpio,
  fakeroot,
  genimage,
  pkgsStatic,
  zstd,

  minimal-linux-kernel,
  kernel ? minimal-linux-kernel,

  extraPackages ? [ ],
  initrdCompressor ? "zstd",
}:

let

  # toybox tailored to be a full distro environment
  toybox = pkgsStatic.toybox.override {
    extraConfig = ''
      CONFIG_DHCP=y
      CONFIG_IP=y
      CONFIG_SH=y
    '';
  };

  # set the compressor and file ending to be used
  compressor = if initrdCompressor != null then initrdCompressor else "cat";
  compressorFileExtension =
    if initrdCompressor == null then
      ""
    else if initrdCompressor == "bzip2" then
      ".bz"
    else if initrdCompressor == "gzip" then
      ".gz"
    else if initrdCompressor == "xz" then
      ".xz"
    else if initrdCompressor == "zstd" then
      ".zst"
    else
      throw "unknown compressor, file extension not known";

  # actual package containing a fully self-contained initrd to run an app
  initrdPkg = stdenv.mkDerivation {
    name = "linux-minimal-initrd";

    dontUnpack = true;

    srcs = [
      toybox
      ./rootfs-skeleton
    ]
    ++ extraPackages;

    nativeBuildInputs = [
      fakeroot
      genimage
      cpio
      zstd
    ];

    /*
      # Notes

      ## Device nodes in initramfs

      The linux kernel always includes a minimal initramfs, even when CONFIG_INITRAMFS_SOURCE is
      not set. It includes device nodes for /dev/console and /dev/tty0. When overriding the built-in
      initramfs via CONFIG_INITRAMFS_SOURCE, those files are missing, and hence /init will fail to
      write anything to stdout. To mitigate the issue, these two device nodes **have** to be present
      in the initramfs. They do not hurt (except for adding a couple hundred bytes) in the case
      where CONFIG_INITRAMFS_SOURCE is not set, so we unconditionally add them.

      See https://stackoverflow.com/questions/10437995/initramfs-built-into-custom-linux-kernel-is-not-running
    */
    buildPhase = ''
      runHook preBuild

      alias print-cmds='set -x'
      alias hide-cmds='{ set +x; } 2>/dev/null'

      # setup fakeroot runner to allow privileged operations like the creation of device nodes via
      # mknod for the cpio archive
      build_dir="$PWD"
      fakeroot -s "$build_dir/.fakeroot-save-file"
      fkr(){
        echo "''${@}"
        fakeroot -i "$build_dir/.fakeroot-save-file" -s "$build_dir/.fakeroot-save-file" -- "''${@}"
      }

      # create rootfs skeleton dir
      mkdir --parent -- rootfs-skeleton
      pushd rootfs-skeleton

      # copy over all assets
      for thing in ''${srcs[@]}
      do
        fkr cp --recursive --no-target-directory -- "$thing" .
      done
      fkr chmod --recursive -- u+rw .
      fkr chown root:root -- .

      # copy over kernel modules
      if [ -d "${kernel}/lib" ]
      then
        fkr cp --recursive --no-target-directory -- "${kernel}/lib" .
      fi

      # create necessary directories and device nodes
      fkr mkdir --parent -- dev proc sys
      fkr mknod -m 622 dev/console c 5 1
      fkr mknod -m 622 dev/tty0 c 4 0

      popd

      # generate the initrd
      fkr genimage --outputpath "$out" --config \
        ${replaceVars ./genimage.cfg {
          inherit
            compressor
            compressorFileExtension
            ;
        }}

      # symlink the kernel and initrd
      ln --symbolic -- ${kernel}/${kernel.target} $out/kernel
      ln --relative --symbolic -- $out/initrd.cpio${compressorFileExtension} $out/initrd

      runHook postBuild
    '';
  };
in
initrdPkg.overrideAttrs (old: {
  passthru = {
    inherit toybox;
    compressor = initrdCompressor;
    inherit compressorFileExtension;

    qemuLauncher = kernel.passthru.qemuLauncher.override {
      extraQemuArgs = [
        "-initrd"
        "${initrdPkg}/initrd"
      ];
    };
  };
})
