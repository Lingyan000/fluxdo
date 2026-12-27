Name: fluxdo
Version: %{app_version}
Release: 1
Summary: Desktop client for the Linux.do community
License: GPL-3.0-only
URL: https://github.com/Lingyan000/fluxdo
Requires: webkitgtk6.0 >= 2.42, /usr/bin/ffmpeg, gstreamer1-plugins-base, gstreamer1-plugins-good
Suggests: gnome-keyring

# Flutter AOT、插件及原生核心已经构建完成。保留与 deb 相同的文件和相对库路径。
%global debug_package %{nil}
%global _build_id_links none
%global __os_install_post %{nil}
%global __provides_exclude_from ^/usr/lib/fluxdo/

%description
FluxDO is a desktop client for the Linux.do community.

%install
mkdir -p "%{buildroot}/usr"
cp -a "%{app_files}/." "%{buildroot}/usr/"

%files
/usr/bin/fluxdo
/usr/lib/fluxdo
/usr/share/applications/*.desktop
/usr/share/doc/fluxdo
/usr/share/icons/hicolor/*/apps/*.png
/usr/share/metainfo/*.xml
/usr/share/mime/packages/*.xml
