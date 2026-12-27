#include "plugin.h"
#include <set>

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

SoupCookie* decode(const Value& args) {
  g_autoptr(SoupCookie) cookie = soup_cookie_new(text(args, "name"), text(args, "value"),
                                                 domain(args), text(args, "path"), -1);
  if (!cookie) return nullptr;
  if (is(get(args, "expiresMillis"), G_VARIANT_TYPE_INT64)) {
    g_autoptr(GDateTime) date =
        g_date_time_new_from_unix_utc(integer(get(args, "expiresMillis")) / 1000);
    if (!date) return nullptr;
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

  return g_steal_pointer(&cookie);
}

void restore(WebKitCookieManager* manager, Value args, Call call) {
  GList* cookies = nullptr;
  for (size_t i = 0; i < count(args); ++i) {
    g_autoptr(SoupCookie) cookie = decode(at(args, i));
    if (!cookie) {
      g_list_free_full(cookies, reinterpret_cast<GDestroyNotify>(soup_cookie_free));
      return error(call, "无法恢复网页会话");
    }
    auto* expires = soup_cookie_get_expires(cookie);
    if (expires && g_date_time_to_unix(expires) <= g_get_real_time() / G_USEC_PER_SEC) continue;
    cookies = g_list_prepend(cookies, g_steal_pointer(&cookie));
  }
  if (!cookies) return success(call);
  webkit_cookie_manager_replace_cookies(
      manager, cookies, nullptr,
      [](GObject* source, GAsyncResult* result, gpointer data) {
        g_autoptr(GError) failure = nullptr;
        webkit_cookie_manager_replace_cookies_finish(WEBKIT_COOKIE_MANAGER(source), result,
                                                     &failure);
        auto call = static_cast<Call>(data);
        if (failure) return error(call, failure->message);
        success(call);
      },
      call);
  g_list_free_full(cookies, reinterpret_cast<GDestroyNotify>(soup_cookie_free));
}

void written(GObject* source, GAsyncResult* result, gpointer data) {
  auto call = static_cast<Call>(data);
  if (WEBKIT_IS_WEBSITE_DATA_MANAGER(source)) {
    return success(call, boolean(webkit_website_data_manager_clear_finish(
                             WEBKIT_WEBSITE_DATA_MANAGER(source), result, nullptr)));
  }
  auto* manager = WEBKIT_COOKIE_MANAGER(source);
  auto finish = g_str_equal(methodName(call), "setCookie")
                    ? webkit_cookie_manager_add_cookie_finish
                    : webkit_cookie_manager_delete_cookie_finish;
  success(call, boolean(finish(manager, result, nullptr)));
}

void received(GObject* source, GAsyncResult* result, gpointer data) {
  auto call = static_cast<Call>(data);
  auto* manager = WEBKIT_COOKIE_MANAGER(source);
  auto args = arguments(call);
  bool remove = g_str_equal(methodName(call), "deleteCookie");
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
      webkit_cookie_manager_delete_cookie(manager, match, nullptr, written, call);
    else
      success(call, boolean(true));
  } else {
    std::vector<Value> values;
    for (auto* it = list; it; it = it->next)
      values.push_back(encode(static_cast<SoupCookie*>(it->data)));
    success(call, array(values));
  }
  g_list_free_full(list, reinterpret_cast<GDestroyNotify>(soup_cookie_free));
}

void setProxy(Engine& engine, Value args, Call call) {
  auto rules = get(args, "rules");
  if (!count(rules)) {
    engine.proxy.reset();
  } else {
    auto rule = at(rules, 0);
    if (count(rules) != 1 || flag(args, "reverse") || count(get(rule, "domains")))
      return error(call, "WebKitGTK 仅支持单一代理与绕过列表");
    auto bypass = get(args, "bypass");
    std::vector<const char*> ignore;
    for (size_t i = 0; i < count(bypass); ++i) ignore.push_back(text(at(bypass, i)));
    ignore.push_back(nullptr);
    auto* url = text(rule, "url");
    bool https = g_str_equal(text(rule, "scheme"), "https");
    auto* settings = webkit_network_proxy_settings_new(https ? nullptr : url, ignore.data());
    if (https) webkit_network_proxy_settings_add_proxy_for_scheme(settings, "https", url);
    engine.proxy.reset(settings);
  }
  // 隐私页面和普通页面只共享代理配置，Cookie 和网站数据仍分别保存。
  std::set<WebKitNetworkSession*> sessions;
  if (engine.session) sessions.insert(engine.session);
  for (const auto& [id, page] : engine.pages) {
    if (page->web()) sessions.insert(webkit_web_view_get_network_session(page->web()));
  }
  for (auto* session : sessions) engine.applyProxy(session);
  success(call);
}
}  // namespace

void Engine::applyProxy(WebKitNetworkSession* target) {
  webkit_network_session_set_proxy_settings(
      target, proxy ? WEBKIT_NETWORK_PROXY_MODE_CUSTOM : WEBKIT_NETWORK_PROXY_MODE_DEFAULT,
      proxy.get());
}

void Engine::storage(const std::string& method, Call call, Value args) {
  if (method == "userAgent") {
    g_autoptr(WebKitSettings) settings = webkit_settings_new();
    return success(call, str(webkit_settings_get_user_agent(settings)));
  }
  if (method == "proxy") return setProxy(*this, args, call);
  auto* manager = webkit_network_session_get_cookie_manager(defaultSession());
  if (method == "restore") return restore(manager, args, call);
  if (method == "setCookie") {
    g_autoptr(SoupCookie) cookie = decode(args);
    if (!cookie) return success(call, boolean(false));
    webkit_cookie_manager_add_cookie(manager, cookie, nullptr, written, call);
  } else if (method == "cookies" && *text(args, "url")) {
    webkit_cookie_manager_get_cookies(manager, text(args, "url"), nullptr, received, call);
  } else if (method == "cookies" || method == "deleteCookie") {
    webkit_cookie_manager_get_all_cookies(manager, nullptr, received, call);
  } else if (method == "clearCookies") {
    webkit_website_data_manager_clear(webkit_network_session_get_website_data_manager(session),
                                      WEBKIT_WEBSITE_DATA_COOKIES, 0, nullptr, written, call);
  } else {
    error(call, "不支持的网页存储操作");
  }
}
}  // namespace flux
