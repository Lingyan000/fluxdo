#include "plugin.h"
#include <shlwapi.h>
#include <urlmon.h>
#include <wincrypt.h>

namespace flux {
namespace {
using Request = ICoreWebView2WebResourceRequest;
using Requested = ICoreWebView2WebResourceRequestedEventArgs;

template <class Headers>
Map collect(Headers* source) {
  Map values;
  com_ptr<ICoreWebView2HttpHeadersCollectionIterator> it;
  if (!source || FAILED(source->GetIterator(it.put()))) return values;
  BOOL more = FALSE;
  it->get_HasCurrentHeader(&more);
  while (more) {
    Wide key, value;
    if (SUCCEEDED(it->GetCurrentHeader(&key.value, &value.value)))
      values.emplace(V(key.str()), V(value.str()));
    if (FAILED(it->MoveNext(&more))) break;
  }
  return values;
}

bool sameDocument(const std::string& a, const std::string& b) {
  return a.compare(0, a.find('#'), b, 0, b.find('#')) == 0;
}

Map describe(Request* request, const std::string& url, bool main) {
  Wide method;
  request->get_Method(&method.value);
  com_ptr<ICoreWebView2HttpRequestHeaders> h;
  request->get_Headers(h.put());
  return {{V("url"), V(url)},
          {V("method"), V(method.str())},
          {V("headers"), V(collect(h.get()))},
          {V("main"), V(main)}};
}

void respond(Environment* env,
             Requested* event,
             int status,
             const std::string& reason,
             const std::string& headers,
             const uint8_t* data = nullptr,
             size_t length = 0) {
  com_ptr<IStream> stream;
  if (data) stream.attach(SHCreateMemStream(data, static_cast<UINT>(length)));
  com_ptr<ICoreWebView2WebResourceResponse> response;
  if (SUCCEEDED(env->CreateWebResourceResponse(stream.get(), status, to_hstring(reason).c_str(),
                                               to_hstring(headers).c_str(), response.put())))
    event->put_Response(response.get());
}

void intercept(Environment* env, Requested* event, const Map& reply) {
  auto status = integer(get(reply, "status"));
  auto reason = text(get(reply, "reason"));
  auto fields = headers(get(reply, "headers"));
  auto type = text(get(reply, "mimeType"));
  auto encoding = text(get(reply, "encoding"));
  if (!type.empty() && fields.find("Content-Type:") == std::string::npos) {
    fields += "Content-Type: " + type;
    if (!encoding.empty()) fields += "; charset=" + encoding;
    fields += "\r\n";
  }
  auto bytes = std::get_if<Bytes>(&get(reply, "data"));
  respond(env, event, status ? status : 200, reason.empty() ? "OK" : reason, fields,
          bytes ? bytes->data() : nullptr, bytes ? bytes->size() : 0);
}
}  // namespace

void Page::resource(Requested* event) {
  COREWEBVIEW2_WEB_RESOURCE_CONTEXT context{};
  event->get_ResourceContext(&context);
  auto env = profile_->env;
  if (context == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_IMAGE && flag(options_, "blockImages"))
    return respond(env.get(), event, 204, "No Content", "");
  const bool document = context == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT;
  const bool navigate = document && flag(options_, "navigation");
  const bool custom = flag(options_, "intercept");
  if (!custom && !navigate && virtualUri_.empty()) return;
  com_ptr<Request> request;
  if (FAILED(event->get_Request(request.put()))) return;
  Wide uri;
  request->get_Uri(&uri.value);
  auto url = uri.str();
  const bool main = document && navigation_ != document_ && sameDocument(url, location_);
  if (main && !virtualUri_.empty()) {
    bool matches = sameDocument(url, virtualUri_);
    virtualUri_.clear();
    auto body = std::move(virtualBody_);
    // 同源文档只能交付给指定请求。地址变化时拒绝回退到真实网络。
    if (!matches) return respond(env.get(), event, 204, "No Content", "");
    return respond(env.get(), event, 200, "OK",
                   "Content-Type: text/html; charset=utf-8\r\nCache-Control: no-store",
                   reinterpret_cast<const uint8_t*>(body.data()), body.size());
  }
  if (!custom && !navigate) return;
  com_ptr<ICoreWebView2Deferral> deferral;
  if (FAILED(event->GetDeferral(deferral.put()))) return;
  auto data = describe(request.get(), url, main);
  data.emplace(V("gesture"), V(main && gesture_));
  data.emplace(V("link"), V(main && gesture_));

  // 保留原始请求及其 POST 正文。等待应用决策时不取消重发，也不会重复触发导航。
  auto complete = [this, env, event = hold(event), deferral](const V& result) {
    if (closed_ || (std::holds_alternative<bool>(result) && !flag(result)))
      respond(env.get(), event.get(), 204, "No Content", "");
    else if (auto fields = std::get_if<Map>(&result))
      intercept(env.get(), event.get(), *fields);
    deferral->Complete();
  };
  if (!navigate) return decide("intercept", std::move(data), complete);
  auto then = [this, custom, main, id = navigation_, data, complete](const V& answer) {
    if (closed_ || !flag(answer)) {
      if (main) cancelNavigation(id);
      return complete(V(false));
    }
    if (custom)
      decide("intercept", data, complete);
    else
      complete(V());
  };
  decide("navigate", std::move(data), std::move(then));
}

void Page::response(ICoreWebView2WebResourceResponseReceivedEventArgs* event) {
  com_ptr<ICoreWebView2WebResourceResponseView> response;
  if (FAILED(event->get_Response(response.put()))) return;
  int status = 0;
  response->get_StatusCode(&status);
  bool error = status >= 400 && flag(options_, "httpError");
  if (!error && !flag(options_, "response")) return;
  com_ptr<Request> request;
  if (FAILED(event->get_Request(request.put()))) return;
  Wide uri;
  request->get_Uri(&uri.value);
  auto url = uri.str();
  bool main = sameDocument(url, location_) && (navigation_ != document_ || progress_ < 100);
  if (main) {
    com_ptr<ICoreWebView2HttpRequestHeaders> h;
    Wide dest;
    if (SUCCEEDED(request->get_Headers(h.put())) &&
        SUCCEEDED(h->GetHeader(L"Sec-Fetch-Dest", &dest.value)) && dest.value)
      main = dest.str() == "document";
  }
  if (!main && !error) return;
  com_ptr<ICoreWebView2HttpResponseHeaders> fields;
  response->get_Headers(fields.put());
  auto values = collect(fields.get());
  if (main && flag(options_, "response"))
    decide("response",
           {{V("url"), V(url)},
            {V("main"), V(true)},
            {V("headers"), V(values)},
            {V("status"), V(status)}},
           [this, id = navigation_](const V& allow) {
             if (!closed_ && id == navigation_ && !allow.IsNull() && !flag(allow)) {
               cancelNavigation(id);
               web_->Stop();
             }
           });
  if (error) {
    Wide reason;
    response->get_ReasonPhrase(&reason.value);
    auto data = describe(request.get(), url, main);
    data.emplace(V("reason"), V(reason.str()));
    data.emplace(V("status"), V(status));
    data.emplace(V("responseHeaders"), V(std::move(values)));
    emit("httpError", V(std::move(data)));
  }
}

void Page::trust(ICoreWebView2ServerCertificateErrorDetectedEventArgs* args) {
  args->put_Action(COREWEBVIEW2_SERVER_CERTIFICATE_ERROR_ACTION_CANCEL);
  Wide uri, pem;
  com_ptr<ICoreWebView2Certificate> cert;
  com_ptr<IUri> address;
  if (FAILED(args->get_RequestUri(&uri.value)) ||
      FAILED(CreateUri(uri.value, Uri_CREATE_CANONICALIZE, 0, address.put())) ||
      FAILED(args->get_ServerCertificate(cert.put())) || !cert ||
      FAILED(cert->ToPemEncoding(&pem.value)))
    return;
  DWORD length = 0;
  if (!CryptStringToBinaryW(pem.value, 0, CRYPT_STRING_BASE64HEADER, nullptr, &length, nullptr,
                            nullptr))
    return;
  Bytes der(length);
  if (!CryptStringToBinaryW(pem.value, 0, CRYPT_STRING_BASE64HEADER, der.data(), &length, nullptr,
                            nullptr))
    return;
  BSTR host = nullptr;
  DWORD port = 443;
  if (address->GetHost(&host) != S_OK || !host) return;
  auto name = to_string(host);
  SysFreeString(host);
  if (address->GetPort(&port) != S_OK) port = 443;
  com_ptr<ICoreWebView2Deferral> deferral;
  if (FAILED(args->GetDeferral(deferral.put()))) return;
  decide("trust",
         {{V("host"), V(name)},
          {V("port"), V(static_cast<int>(port))},
          {V("certificate"), V(std::move(der))}},
         [args = hold(args), deferral](const V& result) {
           if (text(result) == "proceed")
             args->put_Action(COREWEBVIEW2_SERVER_CERTIFICATE_ERROR_ACTION_ALWAYS_ALLOW);
           deferral->Complete();
         });
}
}  // namespace flux
