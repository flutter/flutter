// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_TESTING_FL_TEST_GTK_LOGS_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_TESTING_FL_TEST_GTK_LOGS_H_

#include <string>
#include <vector>

#include <gtk/gtk.h>

namespace flutter {
namespace testing {

/**
 * Ensures that GTK has been initialized. If GTK has not been initialized, it
 * will be initialized using `gtk_init()`. It will also set the GTK log writer
 * function to monitor the log output, recording the log levels and messages
 * that have been received, accessible via {@link
 * fl_get_received_gtk_log_levels} and {@link fl_get_received_gtk_log_messages}.
 *
 * To retrieve the bitfield of recorded log levels, use
 * `fl_get_received_gtk_log_levels()`.
 *
 * @param[in] writer The custom log writer function to use. If `nullptr`, or it
 *      returns G_LOG_WRITER_UNHANDLED, the default log writer function will be
 *      called.
 *
 * @brief Ensures that GTK has been initialized and starts monitoring logs.
 */
void fl_ensure_gtk_init(GLogWriterFunc writer = nullptr);

/**
 * Resets the recorded GTK log levels and messages.
 *
 * @brief Resets the recorded log levels and messages.
 */
void fl_reset_received_gtk_log_levels();

/**
 * Returns a bitfield containing the GTK log levels that have been seen since
 * the last time they were reset.
 *
 * @brief Returns the recorded log levels.
 *
 * @return A `GLogLevelFlags` bitfield representing the recorded log levels.
 */
GLogLevelFlags fl_get_received_gtk_log_levels();

/**
 * Checks if any log of the given level has been seen since the last time the
 * recorded levels were reset.
 *
 * @brief Checks if a log level has been recorded.
 *
 * @param[in] level The log level to check for, e.g. `G_LOG_LEVEL_WARNING`.
 *
 * @return TRUE if a log of this level has been recorded.
 */
bool fl_has_received_gtk_log_level(GLogLevelFlags level);

/**
 * Returns the messages of all logs matching the given level flags that have
 * been seen since the last time the recorded logs were reset.
 *
 * @brief Returns the recorded log messages matching a log level.
 *
 * @param[in] level The log level mask to filter by, e.g. `G_LOG_LEVEL_WARNING`.
 *
 * @return A vector of recorded log message strings.
 */
std::vector<std::string> fl_get_received_gtk_log_messages(GLogLevelFlags level);

}  // namespace testing
}  // namespace flutter
#endif  // FLUTTER_SHELL_PLATFORM_LINUX_TESTING_FL_TEST_GTK_LOGS_H_
