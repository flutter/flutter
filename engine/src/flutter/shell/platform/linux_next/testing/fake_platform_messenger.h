// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_TESTING_FAKE_PLATFORM_MESSENGER_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_TESTING_FAKE_PLATFORM_MESSENGER_H_

#include <map>
#include <string>
#include <utility>
#include <vector>

#include "flutter/shell/platform/linux_next/platform_messenger.h"

namespace flutter {
namespace testing {

// A messenger that records the messages sent to the framework, and that
// tests can send messages from the framework with.
class FakePlatformMessenger : public PlatformMessenger {
 public:
  // |PlatformMessenger|
  void SendMessage(const std::string& channel,
                   const std::vector<uint8_t>& message) override {
    sent_messages.emplace_back(channel, message);
  }

  // |PlatformMessenger|
  void SetMessageHandler(const std::string& channel,
                         MessageHandler handler) override {
    if (handler) {
      handlers[channel] = std::move(handler);
    } else {
      handlers.erase(channel);
    }
  }

  // Sends |message| from the framework on |channel|, returning the
  // response.
  std::vector<uint8_t> Receive(const std::string& channel,
                               const std::vector<uint8_t>& message) {
    std::vector<uint8_t> response;
    auto it = handlers.find(channel);
    if (it != handlers.end()) {
      it->second(message.data(), message.size(),
                 [&response](const std::vector<uint8_t>& r) { response = r; });
    }
    return response;
  }

  std::map<std::string, MessageHandler> handlers;
  std::vector<std::pair<std::string, std::vector<uint8_t>>> sent_messages;
};

}  // namespace testing
}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_TESTING_FAKE_PLATFORM_MESSENGER_H_
