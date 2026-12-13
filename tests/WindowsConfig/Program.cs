using Microsoft.AspNetCore.WebUtilities;
using System.Net;
using System.Text;
using System.Security.Cryptography;

static CloudClients Load(string? registration)
{
    const string defaults = """
        {"googleDesktopClientId":"test-desktop","googleDesktopClientSecret":"","yandexClientId":"test-yandex"}
        """;
    using var config = new MemoryStream(Encoding.UTF8.GetBytes(defaults));
    using var desktop = registration is null ? null : new MemoryStream(Encoding.UTF8.GetBytes(registration));
    return CloudClients.LoadDefaults(config, desktop);
}

static void Reject(string scenario, string registration)
{
    try { Load(registration); }
    catch (InvalidDataException) { return; }
    throw new Exception($"Accepted invalid registration: {scenario}");
}

var registered = Load("""{"installed":{"client_id":"test-desktop","client_secret":"fixture-only"}}""");
if (registered.GoogleDesktopClientId != "test-desktop" || registered.GoogleDesktopClientSecret != "fixture-only")
    throw new Exception("Desktop registration was not loaded.");
if (registered.YandexClientId != "test-yandex")
    throw new Exception("Desktop registration changed the Yandex client.");
if (registered.ForGoogle() != registered)
    throw new Exception("Packaged login must work without reading a user profile.");

CloudClients Override(string json)
{
    using var local = new MemoryStream(Encoding.UTF8.GetBytes(json));
    return registered.WithOverrides(local);
}

if (Override("""{"googleDesktopClientId":"test-desktop","googleDesktopClientSecret":"old-test"}""") != registered ||
    Override("""{"googleDesktopClientId":"","googleDesktopClientSecret":""}""") != registered ||
    Override("""{"googleDesktopClientId":"other"}""") != registered)
    throw new Exception("Old or incomplete local settings disabled automatic login.");
var custom = Override("""{"googleDesktopClientId":"other","googleDesktopClientSecret":"other-test","yandexClientId":"new-yandex"}""");
if (custom != new CloudClients("other", "other-test", "new-yandex"))
    throw new Exception("Explicit development registration was ignored.");
if (Load(null) != new CloudClients("test-desktop", "", "test-yandex"))
    throw new Exception("Developer build lost its defaults.");

Reject("different client", """{"installed":{"client_id":"other-desktop","client_secret":"fixture-only"}}""");
Reject("masked secret", """{"installed":{"client_id":"test-desktop","client_secret":"test-****"}}""");
Reject("masked secret with bullets", """{"installed":{"client_id":"test-desktop","client_secret":"test-••••"}}""");
Reject("malformed JSON", "{");
Reject("web client", """{"web":{"client_id":"test-desktop","client_secret":"fixture-only"}}""");
Console.WriteLine("Windows desktop configuration checks passed.");

using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
var cancel = timeout.Token;
using var loopback = new HttpClient(new HttpClientHandler { UseProxy = false, AllowAutoRedirect = false });
var endpoint = new FakeGoogle();
using var fakeNetwork = new HttpClient(endpoint);
async Task Browser(Uri uri)
{
    var q = QueryHelpers.ParseQuery(uri.Query);
    if (uri.GetLeftPart(UriPartial.Path) != "https://accounts.google.com/o/oauth2/v2/auth" ||
        uri.AbsoluteUri.Contains("fixture-only") || q.ContainsKey("client_secret") ||
        q["client_id"] != "test-desktop" || q["access_type"] != "offline" ||
        q["prompt"] != "select_account consent" || q["scope"] != "https://www.googleapis.com/auth/drive.appdata" ||
        q["code_challenge_method"] != "S256" || q["state"].ToString().Length < 32)
        throw new Exception("Incorrect or unsafe Google authorization URL.");
    endpoint.Challenge = q["code_challenge"].ToString();
    var redirect = new Uri(q["redirect_uri"].ToString());
    if (redirect.Host != "127.0.0.1" || redirect.Scheme != "http" || redirect.Port < 1)
        throw new Exception("Expected a loopback redirect.");
    using var bad = await loopback.GetAsync(redirect + "?state=wrong&code=x", cancel);
    if (bad.StatusCode != HttpStatusCode.BadRequest) throw new Exception("Wrong state accepted.");
    using var good = await loopback.GetAsync(redirect + "?state=" + q["state"] + "&code=fixture-code", cancel);
    good.EnsureSuccessStatusCode();
}
var session = await CloudAuthorisation.Connect("google", registered.ForGoogle(), cancel, Browser, fakeNetwork);
var refreshed = await CloudAuthorisation.Refresh(session, registered.ForGoogle(), cancel, fakeNetwork);
if (session.AccessToken != "test-access" || refreshed.AccessToken != "renewed" || refreshed.RefreshToken != "test-refresh")
    throw new Exception("Login or refresh lost tokens.");
Console.WriteLine("Loopback, state, account choice, S256 PKCE, token exchange and refresh passed.");

sealed class FakeGoogle : HttpMessageHandler
{
    internal string? Challenge { get; set; }
    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
    {
        if (request.RequestUri?.AbsoluteUri != "https://oauth2.googleapis.com/token" || request.Method != HttpMethod.Post)
            throw new Exception("Unexpected token endpoint.");
        var form = QueryHelpers.ParseQuery(await request.Content!.ReadAsStringAsync(cancel));
        if (form["client_id"] != "test-desktop" || form["client_secret"] != "fixture-only")
            throw new Exception("Missing desktop registration.");
        if (form["grant_type"] == "authorization_code")
        {
            var verifier = form["code_verifier"].ToString();
            if (form["code"] != "fixture-code" || verifier.Length < 43 ||
                WebEncoders.Base64UrlEncode(SHA256.HashData(Encoding.ASCII.GetBytes(verifier))) != Challenge)
                throw new Exception("PKCE mismatch.");
            return new(HttpStatusCode.OK) { Content = JsonContent.Create(new { access_token = "test-access", refresh_token = "test-refresh", expires_in = 3600 }) };
        }
        if (form["grant_type"] != "refresh_token" || form["refresh_token"] != "test-refresh" || form.ContainsKey("code"))
            throw new Exception("Malformed refresh request.");
        return new(HttpStatusCode.OK) { Content = JsonContent.Create(new { access_token = "renewed", expires_in = 3600 }) };
    }
}
