#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <set>

#include "../utils/util.h"
#include "channel_delegate.h"

namespace flutter_inappwebview_plugin
{
  namespace {
    // 通道和插件均在所属引擎的平台线程创建/销毁，不跨线程使用此状态。
    thread_local std::multiset<flutter::BinaryMessenger*> shuttingDownMessengers;
  }

  ChannelDelegate::ShutdownScope::ShutdownScope(flutter::BinaryMessenger* messenger)
    : messenger_(messenger) {
    shuttingDownMessengers.insert(messenger_);
  }

  ChannelDelegate::ShutdownScope::~ShutdownScope() {
    shuttingDownMessengers.erase(shuttingDownMessengers.find(messenger_));
  }

  ChannelDelegate::ChannelDelegate(flutter::BinaryMessenger* messenger, const std::string& name) : messenger(messenger)
  {
    channel = std::make_shared<flutter::MethodChannel<flutter::EncodableValue>>(
      this->messenger, name,
      &flutter::StandardMethodCodec::GetInstance()
    );
    channel->SetMethodCallHandler(
      [this](const auto& call, auto result)
      {
        this->HandleMethodCall(call, std::move(result));
      });
    handler_registered_ = true;
  }

  void ChannelDelegate::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {}

  bool ChannelDelegate::IsMessengerShuttingDown(flutter::BinaryMessenger* messenger)
  {
    return shuttingDownMessengers.find(messenger) != shuttingDownMessengers.end();
  }

  void ChannelDelegate::UnregisterMethodCallHandler() const
  {
    if (!handler_registered_) {
      return;
    }
    handler_registered_ = false;
    if (channel && !IsMessengerShuttingDown(messenger)) {
      channel->SetMethodCallHandler(nullptr);
    }
  }

  ChannelDelegate::~ChannelDelegate()
  {
    // 任意早退/插表失败析构时自动幂等注销自身 handler（受 handler_registered_ 与 ShutdownScope 保护）
    UnregisterMethodCallHandler();
    messenger = nullptr;
    channel.reset();
  }
}
