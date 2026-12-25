#include "surface.h"

namespace flux {
namespace {
// Flutter 的次键是右键，WPE 按左中右排列。
unsigned mouseButton(int bits) {
  return bits & 1 ? 1 : bits & 2 ? 3 : bits & 4 ? 2 : bits & 8 ? 4 : bits & 16 ? 5 : 0;
}
}  // namespace

void Surface::input(const std::string& op, Value args) {
  if (op == "bounds") {
    auto extent = [&](const char* key) {
      return std::clamp(static_cast<int>(std::lround(number(args, key))), 1, 16384);
    };
    return resize(extent("width"), extent("height"), std::clamp(number(args, "scale"), 0.5, 8.0));
  }
  if (!active_) return;
  if (op == "focus") {
    if (!flag(args)) buttons_ = 0;
#ifdef HAVE_WPE_PLATFORM
    if (flag(args))
      wpe_view_focus_in(view_);
    else
      wpe_view_focus_out(view_);
#else
    if (flag(args))
      wpe_view_backend_add_activity_state(view_, wpe_view_activity_state_focused);
    else
      wpe_view_backend_remove_activity_state(view_, wpe_view_activity_state_focused);
#endif
    return;
  }
  uint32_t time = g_get_monotonic_time() / 1000;
  auto bits = static_cast<unsigned>(integer(get(args, "modifiers")));
  int key = integer(get(args, "code")), scan = integer(get(args, "scan"));
  bool keyUp = integer(get(args, "type")) == 1;
  std::string type = text(args, "type");
  bool down = type == "down", up = type == "up" || type == "cancel";
  bool touch = is(get(args, "id"), FL_VALUE_TYPE_INT);
  int id = integer(get(args, "id"));
  unsigned button = mouseButton(integer(get(args, "button")));
  unsigned mask = button && !touch ? 1u << (button - 1) : 0;
  if (down) buttons_ |= mask;
#ifdef HAVE_WPE_PLATFORM
  double x = number(args, "x"), y = number(args, "y");
  auto mods = static_cast<WPEModifiers>(bits | (buttons_ << 8));
  auto send = [&](WPEEvent* event) {
    if (!event) return;
    wpe_view_event(view_, event);
    wpe_event_unref(event);
  };
  if (op == "key") {
    send(wpe_event_keyboard_new(keyUp ? WPE_EVENT_KEYBOARD_KEY_UP : WPE_EVENT_KEYBOARD_KEY_DOWN,
                                view_, WPE_INPUT_SOURCE_KEYBOARD, time, mods, scan, key));
  } else if (op == "wheel") {
    send(wpe_event_scroll_new(view_, WPE_INPUT_SOURCE_MOUSE, time, mods, number(args, "dx"),
                              number(args, "dy"), TRUE, FALSE, x, y));
  } else if (touch) {
    auto phase = down               ? WPE_EVENT_TOUCH_DOWN
                 : type == "cancel" ? WPE_EVENT_TOUCH_CANCEL
                 : up               ? WPE_EVENT_TOUCH_UP
                                    : WPE_EVENT_TOUCH_MOVE;
    send(wpe_event_touch_new(phase, view_, WPE_INPUT_SOURCE_TOUCHSCREEN, time, mods, id, x, y));
  } else {
    auto phase = type == "leave"   ? WPE_EVENT_POINTER_LEAVE
                 : type == "enter" ? WPE_EVENT_POINTER_ENTER
                                   : WPE_EVENT_POINTER_MOVE;
    send(wpe_event_pointer_move_new(phase, view_, WPE_INPUT_SOURCE_MOUSE, time, mods, x, y, 0, 0));
    if (button && (down || up))
      send(wpe_event_pointer_button_new(down ? WPE_EVENT_POINTER_DOWN : WPE_EVENT_POINTER_UP, view_,
                                        WPE_INPUT_SOURCE_MOUSE, time, mods, button, x, y,
                                        down ? integer(get(args, "count")) : 0));
  }
#else
  int x = std::lround(number(args, "x") * scale_), y = std::lround(number(args, "y") * scale_);
  auto mods = bits | (buttons_ << 20);
  if (op == "key") {
    wpe_input_keyboard_event event{time, static_cast<unsigned>(key), static_cast<unsigned>(scan),
                                   !keyUp, mods};
    wpe_view_backend_dispatch_keyboard_event(view_, &event);
  } else if (op == "wheel") {
    wpe_input_axis_2d_event event{};
    event.base = {static_cast<wpe_input_axis_event_type>(wpe_input_axis_event_type_motion_smooth |
                                                         wpe_input_axis_event_type_mask_2d),
                  time,
                  x,
                  y,
                  0,
                  0,
                  mods};
    event.x_axis = number(args, "dx") * scale_;
    event.y_axis = number(args, "dy") * scale_;
    wpe_view_backend_dispatch_axis_event(view_, &event.base);
  } else if (touch) {
    auto phase = down ? wpe_input_touch_event_type_down
                 : up ? wpe_input_touch_event_type_up
                      : wpe_input_touch_event_type_motion;
    auto it =
        std::find_if(touches_.begin(), touches_.end(), [id](const auto& p) { return p.id == id; });
    if (it == touches_.end()) {
      if (!down) return;
      touches_.push_back({});
      it = touches_.end() - 1;
    }
    *it = {phase, time, id, x, y};
    wpe_input_touch_event event{touches_.data(), touches_.size(), phase, id, time, mods};
    wpe_view_backend_dispatch_touch_event(view_, &event);
    if (up)
      touches_.erase(it);
    else
      it->type = wpe_input_touch_event_type_null;
  } else {
    wpe_input_pointer_event event{wpe_input_pointer_event_type_motion, time, x, y, 0, 0, mods};
    wpe_view_backend_dispatch_pointer_event(view_, &event);
    if (button && (down || up)) {
      event.type = wpe_input_pointer_event_type_button;
      event.button = button;
      event.state = down;
      wpe_view_backend_dispatch_pointer_event(view_, &event);
    }
  }
#endif
  if (up) buttons_ &= ~mask;
}
}  // namespace flux
