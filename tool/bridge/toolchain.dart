import 'dart:io';

const toolsRoot = '.tooling/bridge-tools';

/// 默认同时生成两条路径。CI 拆分任务时只安装各自需要的工具。
enum BridgeScope {
  all,
  ffi,
  frb;

  static BridgeScope? parse(List<String> args) => switch (args) {
    [] => all,
    ['--ffi-only'] => ffi,
    ['--frb-only'] => frb,
    _ => null,
  };

  Iterable<BridgeTool> get tools =>
      BridgeTool.values.where((tool) => this == all || tool.scope == this);
}

/// 安装、生成和 doctor 共用同一份版本约束。本地工具优先于 PATH。
enum BridgeTool {
  cbindgen('cbindgen', '0.29.4', BridgeScope.ffi),
  frb('flutter_rust_bridge_codegen', '2.13.0', BridgeScope.frb),
  expand('cargo-expand', '1.0.130', BridgeScope.frb);

  const BridgeTool(this.command, this.version, this.scope);

  final String command;
  final String version;
  final BridgeScope scope;

  String get expected => '$command $version';
  File get local =>
      File('$toolsRoot/bin/$command${Platform.isWindows ? '.exe' : ''}');
  String get executable => local.existsSync() ? local.absolute.path : command;

  Future<String?> installedVersion() async {
    try {
      final result = await Process.run(executable, ['--version']);
      if (result.exitCode == 0) return (result.stdout as String).trim();
    } on ProcessException {
      // 新克隆或仅使用已提交的绑定时可以没有生成器。
    }
    return null;
  }

  Future<String?> problem() async {
    final actual = await installedVersion();
    if (actual == expected) return null;
    return '需要 $expected，当前${actual == null ? '不可用' : '为 $actual'}，请运行 mise r bridge:setup';
  }
}
