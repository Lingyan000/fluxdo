#include "plugin.h"

namespace flux {
namespace {
const char* domain(Value args) {
  const char* value = text(args, "domain");
  return *value ? value : text(args, "host");
}

Value encode(SoupCookie* cookie) {
  auto same = soup_cookie_get_same_site_policy(cookie);
  auto v = object({{"name", str(soup_cookie_get_name(cookie))},
                   {"value", str(soup_cookie_get_value(cookie))},
                   {"path", str(soup_cookie_get_path(cookie))},
                   {"domain", str(soup_cookie_get_domain(cookie))},
                   {"isSecure", boolean(soup_cookie_get_secure(cookie))},
                   {"isHttpOnly", boolean(soup_cookie_get_http_only(cookie))},
                   {"sameSite", str(same == SOUP_SAME_SITE_POLICY_STRICT ? "Strict"
                                    : same == SOUP_SAME_SITE_POLICY_LAX  ? "Lax"
                                                                         : "None")}});
  if (auto* date = soup_cookie_get_expires(cookie))
    put(v, "expiresMillis", num(g_date_time_to_unix(date) * 1000));
  return v;
}

void written(GObject* source, GAsyncResult* result, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  if (WEBKIT_IS_WEBSITE_DATA_MANAGER(source)) {
    return success(call, boolean(webkit_website_data_manager_clear_finish(
                             WEBKIT_WEBSITE_DATA_MANAGER(source), result, nullptr)));
  }
  auto* manager = WEBKIT_COOKIE_MANAGER(source);
  auto finish = g_str_equal(fl_method_call_get_name(call), "setCookie")
                    ? webkit_cookie_manager_add_cookie_finish
                    : webkit_cookie_manager_delete_cookie_finish;
  success(call, boolean(finish(manager, result, nullptr)));
}

void received(GObject* source, GAsyncResult* result, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  auto* manager = WEBKIT_COOKIE_MANAGER(source);
  auto args = fl_method_call_get_args(call);
  bool remove = g_str_equal(fl_method_call_get_name(call), "deleteCookie");
  auto finish = remove || !*text(args, "url") ? webkit_cookie_manager_get_all_cookies_finish
                                              : webkit_cookie_manager_get_cookies_finish;
  g_autoptr(GError) problem = nullptr;
  GList* list = finish(manager, result, &problem);
  if (problem) return error(call, problem->message);
  if (remove) {
    // 由 WebKit 返回实际对象，防止丢失安全属性，或误删同名的另一条路径。
    SoupCookie* match = nullptr;
    for (auto* it = list; it; it = it->next) {
      auto* item = static_cast<SoupCookie*>(it->data);
      if (g_strcmp0(soup_cookie_get_name(item), text(args, "name")) ||
          g_strcmp0(soup_cookie_get_path(item), text(args, "path")))
        continue;
      auto* host = string(soup_cookie_get_domain(item));
      auto* target = domain(args);
      if (!g_ascii_strcasecmp(host, target)) {
        match = item;
        break;
      }
      if (!g_ascii_strcasecmp(host + (*host == '.'), target + (*target == '.'))) match = item;
    }
    if (match)
      webkit_cookie_manager_delete_cookie(manager, match, nullptr, written, g_object_ref(call));
    else
      success(call, boolean(true));
  } else {
    auto values = fl_value_new_list();
    for (auto* it = list; it; it = it->next)
      fl_value_append_take(values, encode(static_cast<SoupCookie*>(it->data)));
    success(call, values);
  }
  g_list_free_full(list, reinterpret_cast<GDestroyNotify>(soup_cookie_free));
}

void setProxy(WebKitNetworkSession* session, Value args, Call call) {
  auto rules = get(args, "rules");
  if (!count(rules)) {
    webkit_network_session_set_proxy_settings(session, WEBKIT_NETWORK_PROXY_MODE_DEFAULT, nullptr);
    return success(call);
  }
  auto rule = fl_value_get_list_value(rules, 0);
  if (count(rules) != 1 || flag(args, "reverse") || count(get(rule, "domains")))
    return error(call, "WPE 仅支持单一代理与绕过列表");
  auto bypass = get(args, "bypass");
  std::vector<const char*> ignore;
  for (size_t i = 0; i < count(bypass); ++i)
    ignore.push_back(text(fl_value_get_list_value(bypass, i)));
  ignore.push_back(nullptr);
  auto* url = text(rule, "url");
  bool https = g_str_equal(text(rule, "scheme"), "https");
  auto* settings = webkit_network_proxy_settings_new(https ? nullptr : url, ignore.data());
  if (https) webkit_network_proxy_settings_add_proxy_for_scheme(settings, "https", url);
  webkit_network_session_set_proxy_settings(session, WEBKIT_NETWORK_PROXY_MODE_CUSTOM, settings);
  webkit_network_proxy_settings_free(settings);
  success(call);
}
}  // namespace

void Engine::storage(const std::string& method, Call call, Value args) {
  if (method == "userAgent") {
    g_autoptr(WebKitSettings) settings = webkit_settings_new();
    return success(call, str(webkit_settings_get_user_agent(settings)));
  }
  if (method == "supports") return success(call, boolean(g_str_equal(text(args), "proxyOverride")));
  if (method == "debug") return success(call);
  if (method == "proxy") return setProxy(defaultSession(), args, call);
  if (is(get(args, "env"), FL_VALUE_TYPE_INT)) return error(call, "WPE 不使用 WebView2 数据目录");
  auto* manager = webkit_network_session_get_cookie_manager(defaultSession());
  if (method == "setCookie") {
    g_autoptr(SoupCookie) cookie = soup_cookie_new(text(args, "name"), text(args, "value"),
                                                   domain(args), text(args, "path"), -1);
    if (!cookie) return success(call, boolean(false));
    if (is(get(args, "expiresMillis"), FL_VALUE_TYPE_INT)) {
      g_autoptr(GDateTime) date =
          g_date_time_new_from_unix_utc(integer(get(args, "expiresMillis")) / 1000);
      if (!date) return success(call, boolean(false));
      soup_cookie_set_expires(cookie, date);
    }
    soup_cookie_set_secure(cookie, flag(args, "isSecure"));
    soup_cookie_set_http_only(cookie, flag(args, "isHttpOnly"));
    auto* same = text(args, "sameSite");
    if (*same)
      soup_cookie_set_same_site_policy(cookie,
                                       g_str_equal(same, "Strict") ? SOUP_SAME_SITE_POLICY_STRICT
                                       : g_str_equal(same, "Lax")  ? SOUP_SAME_SITE_POLICY_LAX
                                                                   : SOUP_SAME_SITE_POLICY_NONE);
    webkit_cookie_manager_add_cookie(manager, cookie, nullptr, written, g_object_ref(call));
  } else if (method == "cookies" && *text(args, "url")) {
    webkit_cookie_manager_get_cookies(manager, text(args, "url"), nullptr, received,
                                      g_object_ref(call));
  } else if (method == "cookies" || method == "deleteCookie") {
    webkit_cookie_manager_get_all_cookies(manager, nullptr, received, g_object_ref(call));
  } else if (method == "clearCookies") {
    webkit_website_data_manager_clear(webkit_network_session_get_website_data_manager(session),
                                      WEBKIT_WEBSITE_DATA_COOKIES, 0, nullptr, written,
                                      g_object_ref(call));
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}
}  // namespace flux
