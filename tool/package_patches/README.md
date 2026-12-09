# 第三方 Pub 包通用补丁机制

本目录用于集中管理对第三方 pub.dev 依赖包的**最小化补丁**（例如开放扩展钩子、修复尚未合入上游的关键缺陷），避免将整套第三方库源码直接 vendor 进主仓导致升级与代码审查困难。

> 设计与 [`tool/flutter_patches/`](../flutter_patches/) 对称：补丁只保留最小钩子或必要修复，复杂业务与优化实现统一放在 FluxDO 本仓 `lib/` 中维护。

## 首次拉取 / 日常开发

- 使用项目标准命令（`mise init`、`mise r sync`、`mise dev`、`mise test`、`mise analyze`）时，工具会自动完成补丁应用，**无需手动操作**。
- 如果你直接执行了 `flutter pub get` 并看到 `.tooling/patched_packages/<包名>` 路径不存在的报错，请先运行以下任意一条命令：

```bash
mise r sync
# 或直接运行补丁脚本（不依赖 mise）
dart tool/package_patch.dart
```

- 检查当前工作区所有包补丁状态：

```bash
dart tool/package_patch.dart --check
# 或
mise r doctor
```

## 工作原理

1. `tool/package_patch.dart` 自动扫描 `tool/package_patches/*.patch`，不维护硬编码白名单。
2. 脚本从本地 `PUB_CACHE` 定位干净的原始包（缺失时自动通过 `flutter pub cache add <pkg> --version <base-version>` 拉取），复制到被 `.gitignore` 忽略的工作区目录 `.tooling/patched_packages/<pkg>` 后再执行 `git apply`——**绝不修改全局 `PUB_CACHE`**。
3. 根目录 `pubspec.yaml` 的 `dependency_overrides` 指向 `.tooling/patched_packages/<pkg>`，确保编译与 IDE 跳转读取到一致的补丁后代码。

## 新增补丁

1. 在本目录新建 `<package_name>.patch`（必须使用 LF 行尾，`.gitattributes` 已约束），文件顶部按如下格式声明元信息：

   ```diff
   # package: <package_name>
   # base-version: <exact_version>
   # description: <一句话说明补丁用途>

   diff --git a/lib/... b/lib/...
   ```

2. 在根目录 `pubspec.yaml` 的 `dependency_overrides` 中添加：

   ```yaml
   <package_name>:
     path: .tooling/patched_packages/<package_name>
   ```

3. 运行 `dart tool/package_patch.dart --force` 和 `flutter pub get` 验证应用无冲突，并运行 `mise test:arch`。

## 升级被补丁的依赖包

1. 更新 `pubspec.yaml` 中该包的版本声明；
2. 将对应 `.patch` 头部的 `base-version` 改为新版本，运行 `dart tool/package_patch.dart --force` 验证是否可直接应用；
3. 若出现上下文冲突，在新版本干净源码上重新对齐补丁挂点并更新 `.patch` 文件；
4. 运行对应回归测试与 `mise test:arch` 校验通过。
