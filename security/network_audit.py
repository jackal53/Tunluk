"""Release gate: Tunluk must have no network behaviour. Deny by default, fully offline.
Unexplained findings block; every exception is path + rule + exact line text + count + reason."""
import argparse
import ast
import bisect
import hashlib
import html
import io
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tokenize
from collections import Counter, namedtuple

ROOT = Path(__file__).resolve().parents[1]
Finding = namedtuple('Finding', 'path line rule risk reason')
Exception_ = namedtuple('Exception_', 'path rule text count reason')
EXCEPTIONS = []  # filled at the bottom of this file

# Tool names are built from fragments so this file does not flag itself.
TOOLS = ('cu' 'rl wget nc ncat ssh scp sftp rsync telnet ftp dig nslookup ping host osascript net'
         'cat socat whois traceroute tftp lftp ' 'nsc' 'url dns-sd softwareup' 'date').split()
NET = '(?:' + '|'.join(TOOLS) + ')'
SHT = '(?:' + '|'.join(TOOLS[:13] + TOOLS[-3:] + 'gh brew npm npx pip pip3'.split()) + ')'
_W3 = 'http:' '//www.w3.org/'
NAMESPACES = {(_W3 + x).lower() for x in ('2000/svg', '1999/xhtml', '1999/xlink', 'XML/1998/namespace')}
APPLE_DTD = 'http:' '//www.apple.com/DTDs/PropertyList-1.0.dtd'
SCH = 'https?|wss?|ftps?|sftp|ssh|tcp|udp|rtmps?|rtsp|smb|afp|nfs|imaps?|smtps?|ldaps?|mqtts?|git'
URL = r'(?i)\b(?:' + SCH + r')\??:\\?/\\?/[^\s"\'<>)\\`]*'

ALLOW_MOD = set('AVFoundation AppKit ApplicationServices Carbon CoreGraphics CoreImage CoreText CoreVideo Foundation '
                'PackageDescription QuartzCore ScreenCaptureKit ServiceManagement SwiftUI TunlukCore TunlukFront '
                'UniformTypeIdentifiers XCTest os'.split())
ALLOW_INC = {'TunlukFront.h', 'ApplicationServices/ApplicationServices.h', 'stdbool.h', 'sys/types.h'}
SDK = re.compile(r'(?:CloudKit|MultipeerConnectivity|Sparkle|Firebase\w*|Sentry\w*|Crashlytics|TelemetryDeck|Mixpanel|'
                 r'Amplitude|PostHog|AppCenter\w*|Bugsnag|GoogleAnalytics\w*)\Z')
SOCKH = re.compile(r'(?:sys/socket|netdb|netinet/|arpa/|net/|sys/un|resolv|ifaddrs|dns_sd)')

# ---------------------------------------------------------------- rules
def R(rule, risk, views, pat, reason, veto=None, flags=0):
    return rule, risk, views.split(), re.compile(pat, flags), reason, veto


def _nofunc(v, m):
    return bool(re.search(r'\bfunc\s+$', v[max(0, m.start() - 12):m.start()]))


def _ns(v, m):
    return m.group().lower().rstrip('/') in {n.rstrip('/') for n in NAMESPACES}


def _layout(v, m):
    return bool(re.search(r'layout\s*\([^)]*$', v[max(0, m.start() - 60):m.start()]))


def _attr(v, m):
    val = re.sub(r'[\s\x00-\x1f]', '', html.unescape(next(g for g in m.groups() if g is not None))).lower()
    if m.group().lower().startswith('srcset') and re.search(r'(?:^|,)(?:[a-z][a-z0-9+.-]*:|//)', val):
        return False
    return not (val.startswith('//') or (re.match(r'[a-z][a-z0-9+.-]*:', val) and not val.startswith('data:')))


I, M = re.I, re.M
CR = [
    R('urlsession', 'HIGH', 'code', r'\b(?:NS)?(?:Mutable)?URL(?:Session|Connection|Download|Request)\w*', 'URL loading system makes network requests'),
    R('network-framework', 'HIGH', 'code', r'\bNW[A-Z]\w*|\bnw_[a-z]\w*\s*\(|\b(?:NS)?NetService\w*', 'Network.framework / Bonjour networking API'),
    R('cfnetwork', 'HIGH', 'code', r'\b(?:CFNetwork\w*|CFStreamCreatePairWith\w*|CFHost\w*|CFSocket\w*|CFHTTP\w*|CFReadStreamCreateFor\w*HTTP\w*|SCNetwork\w*)|\bgetStreamsToHost\b', 'CFNetwork / reachability / stream-to-host API'),
    R('socket', 'HIGH', 'code', r'(?<![\w.$])(?:(?:Darwin|Glibc|Foundation)\.)?(?:socket|connect|getaddrinfo|gethostbyname2?|gethostbyaddr|getnameinfo|sendto|recvfrom|sendmsg|recvmsg|bind|listen|accept|socketpair|setsockopt|getifaddrs)\s*\('
      r'|\bNSHost\b|\bHost\s*\.\s*current\s*\(|\bHost\s*\(\s*(?:name|address)\s*:'
      r'|^[ \t]*#[ \t]*(?:include|import)[ \t]*[<"](?:sys/socket|netdb|netinet/|arpa/|net/|sys/un|resolv|ifaddrs|dns_sd)', 'BSD socket / resolver call or header', _nofunc, M),
    R('remote-sdk', 'HIGH', 'code', r'\b(?:CloudKit|CK(?:Container|Database|Record\w*|Query\w*)|NSUbiquitous\w*|MultipeerConnectivity|MCSession|MCPeerID|Sparkle|SUUpdater|SPUUpdater|SPUStandardUpdaterController|SUAppcast|Firebase\w*|FIR[A-Z]\w+|Sentry\w*|Crashlytics|TelemetryDeck|Mixpanel|Amplitude|PostHog|MSAppCenter|AppCenter|Bugsnag|GoogleAnalytics\w*)\b', 'remote service, sync, updater or telemetry SDK'),
    R('remote-ui', 'HIGH', 'code', r'\b(?:AsyncImage|SFSafariViewController|ASWebAuthenticationSession|MKMapView|CLGeocoder)\b|\bAVPlayer(?:Item)?\s*\(\s*url\b', 'UI component that loads remote content'),
    R('webkit', 'MEDIUM', 'code', r'\bWKWebView\s*\(|\bloadHTMLString\b|\bloadSimulatedRequest\b|\bloadRequest\b|\bloadFileURL\b|\.load\s*\(\s*(?:URLRequest|NSURLRequest|NSMutableURLRequest|\w*[rR]eq\w*)\b|\b\w*[wW]eb\w*\.load\s*\(', 'web view construction or navigation'),
    R('webkit-store', 'HIGH', 'code', r'WKWebsiteDataStore\s*\.\s*default\b|websiteDataStore\s*=\s*\.default\b|WKWebsiteDataStore\s*\(\s*forIdentifier', 'persistent web data store (cookies, cache, storage)'),
    R('process', 'MEDIUM', 'code', r'\bProcess\s*(?:\.\s*init\s*)?\(\s*\)|\bProcess\s*\.\s*(?:run|launchedProcess)\b|\bNSTask\b|\bposix_spawn\w*|\bNSUser(?:Unix|AppleScript)Task\b|(?<![\w.$])(?:popen|system|fork|vfork)\s*\(|\bexec[lv]\w*\s*\(', 'spawns another process'),
    R('process-path', 'MEDIUM', 'code', r'\.\s*(?:executableURL|launchPath|executablePath)\s*=(?!=)|\bexecutable\s*:\s*"|\blaunchPath\s*:', 'selects which program a process runs'),
    R('process-args', 'MEDIUM', 'code', r'\.\s*arguments\s*(?:=(?!=)|\+=|\.\s*(?:append|insert|replaceSubrange)\b)|\barguments\s*:\s*\[(?![A-Za-z_]\w*\s*\])', 'sets the arguments of a spawned program'),
    R('process-args', 'MEDIUM', 'lit', r'"(?:executableURL|launchPath)"', 'changes a spawned program through key-value coding'),
    R('net-tool', 'HIGH', 'lit', r'"\s*(?:[\w./~-]*/)?' + NET + r'(?=[\s"])|/(?:(?:usr(?:/local)?|opt/homebrew)/)?s?bin/' + NET + r'\b|[|;&]\s*(?:sudo\s+)?' + NET + r'(?=[\s"])|\$\(\s*' + NET + r'\b|/dev/(?:tcp|udp)/', 'network or remote-execution tool named in a string'),
    R('remote-url', 'HIGH', 'lit', URL + r'|"//[a-z0-9-]+(?:\.[a-z0-9-]+)+', 'remote URL literal', _ns, I),
    R('url-scheme', 'MEDIUM', 'lit', r'"(?:' + SCH + r'):?(?://)?"', 'string builds a network URL scheme', None, I),
    R('url-scheme', 'MEDIUM', 'code', r'\.\s*scheme\s*=(?!=)|\bURLComponents\b', 'builds URLs from components'),
    R('dynamic-url', 'MEDIUM', 'code', r'\b(?:NS)?URL\s*(?:\.\s*init\s*)?\(\s*(?:string|dataRepresentation)\s*:|\.\s*init\s*\(\s*(?:string|dataRepresentation)\s*:|\bURLWith(?:String|DataRepresentation)\b', 'URL created from a dynamic string'),
    R('url-load', 'MEDIUM', 'code', r'\b(?:XMLDocument|XMLParser|NSXMLDocument|NSXMLParser|AVAsset|AVURLAsset|AVPlayerItem|AVAudioPlayer|InputStream|NSInputStream)\s*\(|\bCGImageSourceCreateWithURL\b|\bCGDataProvider(?:\s*\(\s*url\b|CreateWithURL\b)|\b(?:data|string)WithContentsOfURL\b'
      r'|(?:\b(?:Data|String|NSData|NSString|NSDictionary|NSArray|NSImage|CIImage|NSAttributedString)\s*(?:\.\s*init\s*)?|\.\s*init\s*|\binit\s*)\(\s*(?:contentsOf|byReferencing)\w*\s*:(?!\s*URL\s*\(\s*fileURLWithPath\s*:)', 'loader that can fetch a remote URL unless given a file path'),
    R('external-open', 'MEDIUM', 'code', r'\bNSWorkspace\b(?:\s*\.\s*\w+)*?\s*\.\s*open\w*\s*\(|\bLSOpen\w*\s*\(|\bopenApplication\s*\(|\bopenURLs?\b|\.open\s*\(\s*(?:[a-z]\w*[uU][rR][lL]\w*|URL\s*\(|NSURL)', 'hands a URL or app to the system to open'),
    R('dynamic-load', 'MEDIUM', 'code', r'\b(?:dlopen|dlsym|NSClassFromString|NSSelectorFromString|NSProtocolFromString|objc_getClass|NSAppleScript|OSAScript\w*)\b|\bBundle\b[^\n;]*\.load\s*\(\s*\)|\b(?:NS)?Data\s*\(\s*base64Encoded\b', 'loads or decodes code or classes dynamically'),
]
PKG = [R('build-flag', 'HIGH', 'code', r'\bunsafeFlags\b|\.\s*systemLibrary\s*\(|\.\s*plugin\s*\(|\bplugins\s*:|\.\s*(?:linkedFramework|linkedLibrary)\s*\(\s*(?!"ApplicationServices"\s*\))', 'build setting that can link or inject code outside the reviewed set'),
       R('remote-package', 'HIGH', 'code', r'\.\s*(?:package|binaryTarget)\s*\(', 'package dependency or binary target pulled from outside the repo')]
JSR = [
    R('js-fetch', 'HIGH', 'script', r'(?<![\w$])fetch(?![\w$])|\bXMLHttpRequest\b', 'script can issue network requests'),
    R('js-websocket', 'HIGH', 'script', r'\b(?:WebSocket|EventSource|WebTransport|RTCPeerConnection|RTCDataChannel|webkitRTCPeerConnection)\b', 'script can open a realtime network channel'),
    R('js-beacon', 'HIGH', 'script', r'\bsendBeacon\b', 'script can send beacons'),
    R('js-import', 'HIGH', 'script', r'(?<![\w$.])import\s*(?:\(|["\'`]|[\w${*][^;()"\'`]{0,200}?\bfrom\s*["\'`])|\bimportScripts\b|\b(?:Shared)?Worker\s*\(|\bserviceWorker\b', 'script loads other code or workers'),
    R('js-navigation', 'HIGH', 'script', r'(?<![\w$.])(?:(?:window|document|self|top|parent|globalThis)\s*\.\s*)?location\s*(?:=(?!=)|\.\s*(?:href|hash|search|pathname|host|hostname|protocol|port)\s*=(?!=)|\.\s*(?:assign|replace|reload)\s*\()|\bwindow\s*\.\s*open\s*\(|\.\s*href\s*=(?!=)', 'script navigates or opens windows', _layout),
    R('js-dynamic', 'MEDIUM', 'script', r'(?<![\w$])eval\s*\(|\bnew\s+Function\b|(?<![\w$.])Function\s*\(\s*["\'`]|(?<![\w$.])(?:window|globalThis|self)\s*\[|\bset(?:Timeout|Interval)\s*\(\s*["\'`]|\.\s*(?:innerHTML|outerHTML|srcdoc)\s*\+?=(?!=)|\binsertAdjacentHTML\b|\bdocument\s*\.\s*write(?:ln)?\s*\(|\bsetAttribute\s*\(\s*["\'`](?:src|href|srcset|action|formaction|xlink:href|data|srcdoc)["\'`]|\bcreateContextualFragment\b', 'dynamic code evaluation, computed global access or markup injection'),
    R('js-storage', 'LOW', 'script', r'\bdocument\s*\.\s*cookie\b|\b(?:localStorage|sessionStorage|indexedDB)\b|\bcaches\s*\.\s*open\b', 'persistent browser storage'),
    R('js-image-src', 'MEDIUM', 'script', r'\.\s*(?:src|srcset|poster)\s*=(?!=)', 'assigns a resource source at runtime'),
    R('js-bridge', 'LOW', 'script', r'\bwebkit\s*\.\s*messageHandlers\b', 'posts messages to the native app'),
]
HTMLR = [
    R('html-resource', 'HIGH', 'markup', r'<[a-z][^<>]*?[\s"\'/]on[a-z]+\s*=', 'inline event handler attribute', None, I),
    R('html-resource', 'HIGH', 'markup', r'<(?:link|iframe|object|embed|form|base|frame|frameset|applet|portal|bgsound)\b|<meta\b[^>]*http-equiv\s*=\s*["\']?refresh', 'markup element that loads or navigates to resources', None, I),
    R('html-resource', 'HIGH', 'markup', r'\b(?:src|href|xlink:href|action|formaction|poster|srcset|data|background|manifest|ping|cite|longdesc|codebase)\s*=\s*(?:"([^"]*)"|\'([^\']*)\'|([^\s"\'>]+))', 'attribute with a remote or protocol-relative value', _attr, I),
]
CSSR = [R('css-import', 'HIGH', 'style markup', r'@import\b|\burl\(\s*["\']?\s*(?!data:|#)[^\s"\')]', 'stylesheet imports or references an external resource', None, I)]
URLR = R('remote-url', 'HIGH', 'all', URL + r'|["\'`]\s*//[a-z0-9_-]+(?:\.[a-z0-9_-]+)+', 'remote URL literal', _ns, I)
PLR = [
    R('ats', 'HIGH', 'all', r'NSAppTransportSecurity', 'App Transport Security settings'),
    R('entitlement', 'HIGH', 'all', r'com\.apple\.security\.network\.[\w.-]+|com\.apple\.developer\.[\w.-]*icloud[\w.-]*|com\.apple\.developer\.(?:networking|associated-domains|ubiquity)[\w.-]*|aps-environment', 'network, iCloud or push entitlement', None, I),
    R('bonjour', 'HIGH', 'all', r'NSBonjourServices|NSLocalNetworkUsageDescription', 'local network / Bonjour declaration'),
    R('build-flag', 'HIGH', 'all', r'\bOTHER_(?:LD|C|CPLUSPLUS|SWIFT)FLAGS\b', 'linker or compiler flags outside the reviewed set'),
    R('updater', 'HIGH', 'all', r'<key>\s*SU[A-Za-z]+\s*</key>', 'updater configuration key'),
    R('remote-url', 'HIGH', 'all', URL, 'remote URL literal', _ns),
]
_PYN = 'socket|ssl|urllib\\d?|http|requests|httpx|aiohttp|ftplib|smtplib|poplib|imaplib|nntplib|telnetlib|xmlrpc|socketserver|webbrowser|asyncore|asynchat|websockets?|paramiko|pycurl'
_ASG = r'(?:[A-Za-z_]\w*=(?:"[^"]*"|\'[^\']*\'|[^\s;&|]*)[ \t]+)*'
_WRAP = r'(?:(?:sudo|(?:/usr/bin/)?env|arch|xargs|nohup|command(?![ \t]+-[vV])|exec|time|nice|caffeinate|timeout|builtin|stdbuf|setsid)(?:[ \t]+(?:-[^\s;&|]+(?:[ \t]+(?!-)[^\s;&|]+)?|\w+=[^\s;&|]*|\d+[smhd]?))*[ \t]+)*'
_PRE = r'(?:^|-exe[c](?:dir)?[ \t]|[;&|(`{!]|\$\(|\b(?:then|do|else|elif|if|while|until))[ \t]*' + _ASG + _WRAP + _ASG
_TOOLW = r'["\'\\]?(?:[\w./~$-]*/)?' + SHT + r'["\']?(?=[ \t;&|)`]|$)'
SHR = [
    R('shell-network', 'HIGH', 'all', _PRE + _TOOLW
      + r'|' + _PRE + r'["\'\\]?(?:[\w./~$-]*/)?git\b[^\n;&|]*?[ \t](?:push|fetch|pull|clone|ls-remote|remote|submodule|archive|send-email)\b'
      + r'|(?:\b(?:ba|z|da|k)?sh[ \t]+(?:-\S+[ \t]+)*-[a-z]*c[a-z]*[ \t]+|\beval[ \t]+)[^\n]*?(?:["\';&|(`]|\s|\$\()[ \t]*' + _TOOLW
      + r'|\bpython[\d.]*[ \t]+(?:-\S+[ \t]+)*-m[ \t]+(?:pip|ensurepip)\b'
      + r'|\b(?:python[\d.]*|perl|ruby|node|php|deno|bun)[ \t]+(?:-\S+[ \t]+)*-[a-z]*[ec]\b[^\n]*?\b(?:socket|urllib|https?|requests|net/http|open-uri|IO::Socket|LWP|HTTP::Tiny|fetch|ssl|ftplib|smtplib|dgram|child_process|XMLHttpRequest|WebSocket|aiohttp|httpx)\b'
      + r'|\bopenssl\b[ \t]+s_client\b|^[ \t]*(?:from|import)[ \t]+(?:' + _PYN + r')\b'
      + r'|/dev/(?:tcp|udp)/|\bhttp\.server\b|\bSimpleHTTPServer\b', 'shell command that reaches the network', None, M),
    R('shell-apple-service', 'MEDIUM', 'all', r'\b(?:notarytool|stapler|altool)\b|\bcodesign\b[^\n]*--timestamp(?!=none)', 'contacts an Apple service (release tooling)'),
    R('remote-url', 'HIGH', 'all', URL, 'remote URL literal', _ns),
]
PYR = [
    R('dynamic-load', 'MEDIUM', 'all', r'\b__import__\s*\(|(?<![\w.])(?:eval|exec)\s*\(', 'loads or evaluates code dynamically'),
    R('net-tool', 'HIGH', 'all', r'["\']\s*(?:[\w./~-]*/)?' + NET + r'(?:\s[^"\'\n]*)?["\']', 'network or remote-execution tool named as a string'),
    R('py-shell', 'MEDIUM', 'all', r'\bshell\s*=\s*True\b|\bos\.(?:system|popen)\s*\(', 'runs a command through a shell'),
    R('remote-url', 'HIGH', 'all', URL, 'remote URL literal', _ns),
]

# ---------------------------------------------------------------- lexers: each returns (views, extra hits, unterminated offsets)
_BL = re.compile(r'[^\n]')


def _blank(s):
    return _BL.sub(' ', s)


_NXT = re.compile(r'[/"#\'()]')
_BRE = re.compile(r'["\\\n]')
IMP = re.compile(r'(?:^|[;{}])[ \t]*(?:@[A-Za-z_]\w*(?:\([^)\n]*\))?[ \t]+)*import[ \t]+(?:(?:typealias|struct|class|enum|protocol|let|var|func)[ \t]+)?([A-Za-z_]\w*)|@import[ \t]+([A-Za-z_]\w*)', M)
CINC = re.compile(r'^[ \t]*#[ \t]*(?:include|import)[ \t]*[<"]([^>"\n]+)[>"]', M)


def _lex_c(t, name):
    swift = name.endswith('.swift')
    n = len(t)
    code = list(t)
    lit = ['\n' if c == '\n' else ' ' for c in t]
    bad, stack = [], []

    def blank(a, b):
        for k in range(a, b):
            if code[k] != '\n':
                code[k] = ' '

    def body(i, h, multi):
        close, hs = ('"""' if multi else '"'), '#' * h
        while True:
            m = _BRE.search(t, i)
            if not m:
                lit[i:n] = t[i:n]
                return n, 'bad'
            j, c = m.start(), t[m.start()]
            lit[i:j] = t[i:j]
            if c == '\n':
                if multi:
                    i = j + 1
                    continue
                return j, 'bad'
            if c == '"':
                if t.startswith(close + hs, j):
                    lit[j] = '"'
                    return j + len(close) + h, 'end'
                lit[j], i = '"', j + 1
            elif swift:
                if not t.startswith(hs, j + 1):
                    i = j + 1
                    continue
                k = j + 1 + h
                if k < n and t[k] == '(':
                    return k + 1, 'interp'
                i = min(k + 1, n)
                lit[j:i] = t[j:i]
            else:
                i = min(j + 2, n)
                lit[j:i] = t[j:i]

    def string(i, h, multi):
        j, st = body(i, h, multi)
        if st == 'interp':
            stack.append([h, multi, 0])
        elif st == 'bad':
            bad.append(j)
        return j

    i = 0
    while True:
        m = _NXT.search(t, i)
        if not m:
            break
        i = m.start()
        c, d = t[i], t[i + 1:i + 2]
        if c == '/' and d == '/':
            j = t.find('\n', i)
            j = n if j < 0 else j
            blank(i, j)
            i = j
        elif c == '/' and d == '*':
            depth, j = 1, i + 2
            while j < n and depth:
                if swift and t.startswith('/*', j):
                    depth, j = depth + 1, j + 2
                elif t.startswith('*/', j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            if depth:
                bad.append(i)  # keep the text visible instead of hiding it
                i += 2
            else:
                blank(i, j)
                i = j
        elif c == '"' or (swift and c == '#'):
            k = i
            while swift and k < n and t[k] == '#':
                k += 1
            if t[k:k + 1] != '"':
                i = max(k, i + 1)
                continue
            multi = swift and t.startswith('"""', k)
            lit[k] = '"'
            i = string(k + (3 if multi else 1), k - i, multi)
        elif c == "'" and not swift:
            j = i + 1
            while j < n and t[j] != "'":
                if t[j] == '\n':
                    bad.append(j)
                    break
                j += 2 if t[j] == '\\' else 1
            i = j + 1
        elif swift and stack and c in '()':
            if c == '(':
                stack[-1][2] += 1
                i += 1
            elif stack[-1][2]:
                stack[-1][2] -= 1
                i += 1
            else:
                h, multi, _ = stack.pop()
                i = string(i + 1, h, multi)
        else:
            i += 1
    if stack:
        bad.append(n)
    code = ''.join(code)
    return {'code': code, 'lit': ''.join(lit)}, _imports(code) + _wsvars(code), bad


def _wsvars(code):
    out = []
    for v in {m.group(1) for m in re.finditer(r'\b(?:let|var)\s+(\w+)\s*(?::\s*NSWorkspace\s*)?=\s*(?:NSWorkspace\b|\.shared\b)', code)}:
        out += [(m.start(), 'external-open', 'MEDIUM', 'hands a URL or app to the system to open') for m in re.finditer(r'\b' + v + r'\s*\.\s*open\w*\s*\(', code)]
    return out


def _stmt(code, lit, a):
    """Whole statement starting at offset a (bracket-balanced, continued over trailing operators), whitespace collapsed."""
    n, i, depth, ln = len(code), a, 0, 0
    while i < n:
        c = code[i]
        if c in '([{' and lit[i] == ' ':
            depth += 1
        elif c in ')]}' and lit[i] == ' ':
            depth -= 1
        elif c == '\n':
            ln += 1
            prev = code[a:i].rstrip()
            nxt = code[i:].lstrip()[:2]
            if ln > 60 or (depth <= 0 and not prev.endswith(tuple('+-*/%&|=,.?:<>')) and not nxt.startswith(('.', '+', '?', ':', '&&', '||'))):
                break
        i += 1
    t = ' '.join(code[a:i].split())
    return t if len(t) <= 300 else 'sha256:' + hashlib.sha256(t.encode()).hexdigest()


def _jsstmt(s, a):
    """JS statement from offset a: through a whole template literal, else to ; or newline; hashed when long."""
    n, i, st = len(s), a, []
    while i < n:
        c = s[i]
        if st and st[-1] == 'T':
            if c == '\\':
                i += 2
                continue
            if c == '`':
                st.pop()
            elif c == '$' and s[i + 1:i + 2] == '{':
                st.append('{')
                i += 1
        elif c == '`':
            st.append('T')
        elif c == '{' and st:
            st.append('{')
        elif c == '}' and st and st[-1] == '{':
            st.pop()
        elif not st and c in ';\n':
            break
        i += 1
    t = ' '.join(s[a:i].split())
    return t if len(t) <= 300 else 'sha256:' + hashlib.sha256(t.encode()).hexdigest()


def _imports(code):
    out = []
    for m in IMP.finditer(code):
        mod = m.group(1) or m.group(2)
        pos = m.start(1) if m.group(1) else m.start(2)
        if mod == 'Network':
            out.append((pos, 'network-framework', 'HIGH', 'imports the Network framework'))
        elif mod == 'CFNetwork':
            out.append((pos, 'cfnetwork', 'HIGH', 'imports CFNetwork'))
        elif SDK.match(mod):
            out.append((pos, 'remote-sdk', 'HIGH', 'imports a remote service, sync, updater or telemetry SDK'))
        elif mod not in ALLOW_MOD:
            out.append((pos, 'unreviewed-module', 'MEDIUM', 'module is not in the reviewed allowlist'))
    for m in CINC.finditer(code):
        p = m.group(1)
        if SOCKH.match(p):
            continue
        if p.startswith('Network/'):
            out.append((m.start(1), 'network-framework', 'HIGH', 'includes a Network framework header'))
        elif p.startswith('CFNetwork/'):
            out.append((m.start(1), 'cfnetwork', 'HIGH', 'includes a CFNetwork header'))
        elif p not in ALLOW_INC:
            out.append((m.start(1), 'unreviewed-module', 'MEDIUM', 'header is not in the reviewed allowlist'))
    return out


_TRAIL = ' //'


def _trail(ln):
    p = ln.find(_TRAIL)
    while p >= 0:
        q = re.sub(r'\\.', '', ln[:p])
        if q.count('"') % 2 == 0 and q.count("'") % 2 == 0 and q.count('`') % 2 == 0:
            return ln[:p] + ' ' * (len(ln) - p)
        p = ln.find(_TRAIL, p + 1)
    return ln


def _strip_js(s, lc, base, bad):
    """Blank comments, keeping offsets. Only conservative forms; unsure text is kept."""
    lines, out, inb = s.split('\n'), [], -1
    for i, ln in enumerate(lines):
        if inb >= 0:
            k = ln.find('*/')
            if k < 0:
                out.append(' ' * len(ln))
                continue
            ln, inb = ' ' * (k + 2) + ln[k + 2:], -1
        else:
            st = ln.lstrip()
            if lc and st.startswith('//') and '${' not in st:
                out.append(' ' * len(ln))
                continue
            if st.startswith('/*'):
                a = len(ln) - len(st)
                k = ln.find('*/', a + 2)
                if k < 0:
                    inb = i
                    out.append(' ' * len(ln))
                    continue
                ln = ln[:a] + ' ' * (k + 2 - a) + ln[k + 2:]
        out.append(_trail(ln) if lc and len(ln) < 2000 else ln)
    if inb >= 0:
        bad.append(base + sum(len(x) + 1 for x in lines[:inb]))
        out[inb:] = lines[inb:]
    return '\n'.join(out)


_TOK = re.compile(r'<!--|<script\b|<style\b', I)


def _lex_web(t, name):
    bad, extra = [], []
    ext = os.path.splitext(name)[1].lower()
    if ext in ('.js', '.mjs', '.css'):
        s = _strip_js(t, ext != '.css', 0, bad)
        return {'script' if ext != '.css' else 'style': s, 'all': s, 'markup': '', 'style' if ext != '.css' else 'script': ''}, extra, bad
    parts = {'markup': [], 'script': [], 'style': [], 'all': []}

    def put(kind, s):
        for k in ('markup', 'script', 'style'):
            parts[k].append(s if k == kind else _blank(s))
        parts['all'].append(s)

    pos = 0
    while True:
        m = _TOK.search(t, pos)
        if not m:
            put('markup', t[pos:])
            break
        put('markup', t[pos:m.start()])
        tag = m.group().lower()
        if tag == '<!--':
            e = t.find('-->', m.end())
            if e < 0:
                bad.append(m.start())
                put('markup', t[m.start():])
                break
            put('markup', _blank(t[m.start():e + 3]))
            pos = e + 3
            continue
        gt = t.find('>', m.end())
        if gt < 0:
            put('markup', t[m.start():])
            break
        put('markup', t[m.start():gt + 1])
        c = re.compile('</' + tag[1:] + r'\b', I).search(t, gt + 1)
        e = c.start() if c else len(t)
        if tag == '<script':
            put('script', _strip_js(t[gt + 1:e], True, gt + 1, bad))
        else:
            put('style', _strip_js(t[gt + 1:e], False, gt + 1, bad))
        pos = e
    views = {k: ''.join(v) for k, v in parts.items()}
    if ext in ('.html', '.htm'):
        extra = [(o, 'csp', 'HIGH', r) for o, r in _csp(views['markup'])]
    return views, extra, bad


_SAFE_SRC = re.compile(r"'(?:none|self|unsafe-inline|strict-dynamic|unsafe-hashes|nonce-[\w+/=-]+|sha(?:256|384|512)-[\w+/=-]+)'\Z")
_FLAG_DIR = {'sandbox', 'upgrade-insecure-requests', 'block-all-mixed-content', 'require-trusted-types-for', 'trusted-types'}


def _csp(mk):
    metas = [m for m in re.finditer(r'<meta\b[^>]*>', mk, I) if re.search(r'http-equiv\s*=\s*["\']?\s*content-security-policy', m.group(), I)]
    if len(metas) != 1:
        return [(metas[0].start() if metas else 0, 'expected exactly one CSP meta, found %d' % len(metas))]
    m, out = metas[0], []
    sc, head, hend = (re.search(p, mk, I) for p in (r'<script\b', r'<head\b', r'</head\b'))
    if not (head and head.start() < m.start() and (not hend or m.start() < hend.start())):
        out.append('CSP meta is not inside head')
    if sc and m.start() > sc.start():
        out.append('CSP meta comes after the first script')
    c = re.search(r'\bcontent\s*=\s*(?:"([^"]*)"|\'([^\']*)\')', m.group(), I)
    if not c:
        return [(m.start(), r) for r in out + ['CSP meta has no content']]
    d = {}
    for part in (c.group(1) if c.group(1) is not None else c.group(2)).split(';'):
        w = part.split()
        if w:
            if w[0].lower() in d:
                out.append('duplicate directive ' + w[0].lower())
            d.setdefault(w[0].lower(), [x.lower() for x in w[1:]])
    for k in ('default-src', 'connect-src', 'font-src', 'base-uri', 'form-action'):
        if d.get(k) != ["'none'"]:
            out.append("%s is missing or not 'none'" % k)
    if not d.get('img-src') or not set(d['img-src']) <= {'data:', "'none'"}:
        out.append('img-src is missing or allows more than data:')
    for k, v in d.items():
        if k in ('script-src', 'style-src'):
            if not all(_SAFE_SRC.match(x) for x in v) or "'unsafe-eval'" in v:
                out.append('%s allows a host, scheme, wildcard or eval' % k)
        elif k not in _FLAG_DIR and k not in ('default-src', 'connect-src', 'font-src', 'base-uri', 'form-action', 'img-src') and v != ["'none'"]:
            out.append("%s must be 'none'" % k)
    return [(m.start(), r) for r in out]


def _lex_plist(t, name):
    bad, out, pos = [], [], 0
    t = re.sub(r'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1\.0//EN" "' + re.escape(APPLE_DTD) + '">', lambda m: _blank(m.group()), t)
    if name.endswith('.xcconfig'):
        t = re.sub(r'(?m)^[ \t]*//.*$', lambda m: _blank(m.group()), t)
    while True:
        a = t.find('<!--', pos)
        if a < 0:
            out.append(t[pos:])
            break
        e = t.find('-->', a + 4)
        if e < 0:
            bad.append(a)
            out.append(t[pos:])
            break
        out += [t[pos:a], _blank(t[a:e + 3])]
        pos = e + 3
    return {'all': ''.join(out)}, [], bad


def _lex_sh(t, name):
    out = []
    for ln in t.split('\n'):
        for m in re.finditer(r'(?:^|(?<=\s))#', ln):
            q = re.sub(r'\\.', '', ln[:m.start()])
            if q.count('"') % 2 == 0 and q.count("'") % 2 == 0:
                ln = ln[:m.start()] + ' ' * (len(ln) - m.start())
                break
        out.append(ln)
    return {'all': '\n'.join(out)}, [], []


_PYCALL = {'open_connection', 'start_server', 'create_connection', 'create_server', 'open_unix_connection', 'start_unix_server',
           'create_datagram_endpoint', 'sock_connect', 'getaddrinfo', 'getnameinfo'}
_PYVERB = set('push fetch pull clone ls-remote remote submodule archive send-email'.split())
_PYTOOL = set('pip pip3 npm npx brew gh notarytool stapler altool'.split())


def _dotted(n):
    out = []
    while isinstance(n, ast.Attribute):
        out.append(n.attr)
        n = n.value
    return '.'.join(reversed(out + ([n.id] if isinstance(n, ast.Name) else [])))


def _cmdseq(seq):
    b = seq[0].rsplit('/', 1)[-1] if seq else ''
    return (b in _PYTOOL or (b == 'git' and _PYVERB & set(seq[1:])) or _PYTOOL & {'notarytool', 'stapler'} & set(seq)
            or any(x == '-m' and y in {'pip', 'ensurepip'} for x, y in zip(seq, seq[1:])))


def _py_ast(t, starts):
    out = []

    def at(n, rule, risk, why):
        out.append((starts[n.lineno - 1] + n.col_offset, rule, risk, why))

    def net(mod):
        return re.fullmatch('(?:' + _PYN + ')', mod.split('.')[0]) or mod.startswith('multiprocessing.connection')

    for n in ast.walk(ast.parse(t)):
        if isinstance(n, (ast.Import, ast.ImportFrom)):
            mods = [a.name for a in n.names] if isinstance(n, ast.Import) else [n.module or '']
            for m in mods:
                if net(m):
                    at(n, 'py-network', 'HIGH', 'imports a network module')
                elif m.split('.')[0] == 'importlib':
                    at(n, 'dynamic-load', 'MEDIUM', 'loads or evaluates code dynamically')
            if isinstance(n, ast.ImportFrom) and ((n.module or '') in ('asyncio', 'multiprocessing') and any(a.name in _PYCALL | {'connection'} for a in n.names)):
                at(n, 'py-network', 'HIGH', 'imports a network function')
        elif isinstance(n, ast.Attribute) and _dotted(n) == 'multiprocessing.connection':
            at(n, 'py-network', 'HIGH', 'uses multiprocessing connections')
        else:
            seq = []
            if isinstance(n, ast.Call):
                d = _dotted(n.func)
                if d.startswith('asyncio.') and d.split('.')[-1] in _PYCALL:
                    at(n, 'py-network', 'HIGH', 'asyncio network call')
                seq = n.args
            elif isinstance(n, (ast.List, ast.Tuple)):
                seq = n.elts
            seq = [a.value for a in seq if isinstance(a, ast.Constant) and isinstance(a.value, str)]
            if seq and _cmdseq(seq):
                at(n, 'net-tool', 'HIGH', 'command list names a network-capable tool')
    return out


def _lex_py(t, name):
    starts, chars = [0] + [m.end() for m in re.finditer('\n', t)], list(t)
    try:
        for tk in tokenize.generate_tokens(io.StringIO(t).readline):
            if tk.type == tokenize.COMMENT:
                a, b = starts[tk.start[0] - 1] + tk.start[1], starts[tk.end[0] - 1] + tk.end[1]
                chars[a:b] = ' ' * (b - a)
        extra = _py_ast(t, starts)
    except (tokenize.TokenError, SyntaxError, ValueError):
        return {'all': t}, [], [0]
    return {'all': ''.join(chars)}, extra, []


_ALLOWED_ON = {'push', 'pull_request'}


def _yaml_triggers(raw, text):
    """Allowlist for the `on:` events of a workflow (scalar, list, flow list and block forms)."""
    if not re.search(r'(?m)^jobs[ \t]*:', raw):
        return []
    lines, out, found, pos = raw.split('\n'), [], False, 0
    starts = [0]
    for ln in lines:
        starts.append(starts[-1] + len(ln) + 1)

    def bad(i, why):
        out.append((starts[i], 'workflow-trigger', 'HIGH', why))

    for i, ln in enumerate(lines):
        m = re.match(r'(?:on|"on"|\'on\')[ \t]*:(.*)$', ln)
        if not m:
            continue
        found = True
        rest = m.group(1).strip()
        if rest:
            names = [x.strip().strip('"\'') for x in rest.strip('[]').split(',')]
            if not rest.startswith('{') and all(n in _ALLOWED_ON for n in names):
                continue
            bad(i, 'workflow event is not in the allowlist (push, pull_request)')
            continue
        block = []
        for j in range(i + 1, len(lines)):
            if lines[j].strip() and not lines[j][0].isspace():
                break
            if lines[j].strip():
                block.append(j)
        if not block:
            bad(i, 'workflow has no readable on: events')
            continue
        ind = min(len(lines[j]) - len(lines[j].lstrip()) for j in block)
        for j in block:
            if len(lines[j]) - len(lines[j].lstrip()) != ind:
                continue
            e = re.match(r'[ \t]*(?:-[ \t]+)?["\']?([\w-]+)["\']?[ \t]*(?::|$)', lines[j])
            if not (e and e.group(1) in _ALLOWED_ON):
                bad(j, 'workflow event is not in the allowlist (push, pull_request)')
    if not found:
        out.append((0, 'workflow-trigger', 'HIGH', 'workflow has no on: events the audit can read'))
    return out


def _lex_yaml(t, name):
    """YAML / GitHub workflow files. 'raw' keeps keys and values (comments blanked); 'all' also blanks the
    leading `key:` of each line so a `run: <command>` value is checked like a shell line."""
    raw = _lex_sh(t, name)[0]['all']
    cmd = re.sub(r'(?m)^((?:[ \t]*-)*[ \t]*)([\w.-]+:[ \t]+)', lambda m: ' ' * len(m.group(1) + m.group(2)), raw)
    return {'all': cmd, 'raw': raw}, _yaml_triggers(raw, t), []


LEX = {'c': _lex_c, 'yaml': _lex_yaml, 'html': _lex_web, 'js': _lex_web, 'css': _lex_web, 'plist': _lex_plist, 'sh': _lex_sh, 'py': _lex_py}
_PIN = (r'(?:\./\.github/actions/(?!\S*\.\.)[\w./-]+'
        r'|actions/[\w-][\w.-]*(?:/(?!\S*\.\.)[\w./-]+)?@[0-9a-f]{40})')
_YK = r'(?<![\w-])["\']?'
YAMLR = [
    SHR[0], SHR[1],
    R('remote-url', 'HIGH', 'raw', URL, 'remote URL literal', _ns, I),
    R('workflow-action', 'HIGH', 'raw', _YK + r'uses["\']?[ \t]*:(?![ \t]*["\']?' + _PIN + r'["\']?[ \t]*$)[^\n]*',
      'action reference is not a local .github/actions path or an actions/ action pinned to a full commit SHA', None, M | I),
    R('workflow-form', 'HIGH', 'raw', r'(?<![${])\{|^[ \t-]*\?[ \t]|"[^"\n]*\\[xuU][0-9a-fA-F]{2}',
      'flow mapping, complex key or escaped key: not reviewable, use plain block YAML', None, M),
    R('workflow-secret', 'HIGH', 'raw', r'\bsecrets\b|\bGITHUB_TOKEN\b|\bgithub\s*\.\s*token\b', 'workflow reads secrets or the token', None, I),
    R('workflow-permission', 'HIGH', 'raw', _YK + r'[\w-]+["\']?[ \t]*:[ \t]*["\']?write(?:-all)?\b|\bpermissions\s*:\s*["\']?write-all', 'workflow requests write access', None, I),
    R('workflow-container', 'HIGH', 'raw', _YK + r'(?:container|services|image)["\']?[ \t]*:', 'workflow pulls a container image', None, I),
    R('workflow-runner', 'HIGH', 'raw', _YK + r'runs-on["\']?[ \t]*:(?![ \t]*["\']?(?:macos-26|macos-15|macos-latest)["\']?[ \t]*$)[^\n]*',
      'runs-on is not a GitHub-hosted macos-26, macos-15 or macos-latest runner', None, M | I),
    R('workflow-shell', 'HIGH', 'raw', _YK + r'shell["\']?[ \t]*:', 'custom shell for a run step', None, I),
    R('workflow-fetch', 'HIGH', 'all', r'\bswift[ \t]+package\b|\bxcodebuild\b[^\n]*-resolvePackageDependencies', 'resolves or manages package dependencies (network)'),
]
RULES = {'c': CR, 'yaml': YAMLR, 'html': JSR + HTMLR + CSSR + [URLR], 'js': JSR + [URLR], 'css': CSSR + [URLR], 'plist': PLR, 'sh': SHR, 'py': PYR}
_SUF = {}
for _l, _s in (('c', '.swift .m .mm .c .h .cc .cpp'), ('js', '.js .mjs'), ('html', '.html .htm .svg'), ('css', '.css'),
               ('plist', '.plist .entitlements .xcconfig'), ('sh', '.sh .bash'), ('py', '.py'), ('yaml', '.yml .yaml')):
    _SUF.update({x: _l for x in _s.split()})
_MAGIC = {'.png': (b'\x89PNG\r\n\x1a\n',), '.icns': (b'icns',), '.tiff': (b'II*\0', b'MM\0*'), '.tif': (b'II*\0', b'MM\0*'),
          '.gif': (b'GIF87a', b'GIF89a'), '.jpg': (b'\xff\xd8\xff',), '.jpeg': (b'\xff\xd8\xff',)}

# ---------------------------------------------------------------- scanning
def _scan(path, text):
    """-> [(Finding, key text)] with comments ignored, no exceptions applied."""
    name = path.rsplit('/', 1)[-1]
    lang = _SUF.get(os.path.splitext(name)[1].lower())
    if lang is None:
        return [(Finding(path, 0, 'unreviewed-file', 'MEDIUM', 'no review rules for this file type'), '')]
    views, extra, bad = LEX[lang](text, name)
    extra = extra + [(o, 'unparsed-source', 'HIGH', 'unterminated comment, string or tag; the rest cannot be reviewed') for o in bad]
    rules = RULES[lang] + (PKG if name == 'Package.swift' else [])
    starts = [0] + [m.end() for m in re.finditer('\n', text)]
    seen, out = set(), []

    def add(off, end, rule, risk, reason):
        ln = bisect.bisect_right(starts, off)
        a = starts[ln - 1]
        b = starts[ln] - 1 if ln < len(starts) else len(text)
        short = b - a <= 300
        key = (rule, ln if short else off, reason)
        if key not in seen:
            seen.add(key)
            tx = text[a:b].strip() if short else text[max(a, off - 30):min(b, end + 30)]
            if lang == 'c' and rule in ('process', 'process-path', 'process-args'):
                tx = _stmt(views['code'], views['lit'], a)
            elif rule == 'js-dynamic' and re.match(r'\.\s*(?:inner|outer)HTML', text[off:end]):
                tx = _jsstmt(views['script'], off)
            out.append((Finding(path, ln, rule, risk, reason), tx))

    for rule, risk, vs, rx, reason, veto in rules:
        for v in vs:
            s = views.get(v, '')
            for m in rx.finditer(s):
                if not (veto and veto(s, m)):
                    add(m.start(), m.end(), rule, risk, reason)
    for off, rule, risk, reason in extra:
        add(off, off, rule, risk, reason)
    return sorted(out, key=lambda h: (h[0].line, h[0].rule))


def scan_text(path, text):
    return [f for f, _ in _scan(str(path), text)]


def _apply(hits, exceptions, scanned, strict=False):
    by, out, used, keys = {}, [], 0, set()
    for f, tx in hits:
        by.setdefault((f.path, f.rule, tx), []).append(f)
    for e in exceptions:
        k = (e.path, e.rule, e.text)
        if not e.reason.strip() or k in keys:
            out.append(Finding(e.path, 0, 'invalid-exception', 'HIGH', 'exception has no reason or is duplicated'))
            continue
        keys.add(k)
        got = by.get(k, [])
        if len(got) == e.count:
            used += 1
            by.pop(k, None)
        elif len(got) > e.count:
            by[k] = [g._replace(reason=g.reason + ' (more occurrences than the exception allows)') for g in got]
        elif strict or e.path in scanned:
            out.append(Finding(e.path, 0, 'stale-exception', 'MEDIUM', 'exception for %s matches %d of %d expected occurrences' % (e.rule, len(got), e.count)))
    return [f for v in by.values() for f in v] + out, used


def _one(name, full, look, hits, st, scanned):
    k = os.path.splitext(name)[1].lower()
    if os.path.islink(full) or not os.path.isfile(full):
        hits.append((Finding(look, 0, 'unreviewed-file', 'MEDIUM', 'symlink or special file'), ''))
    elif name in ('LICENSE', '.gitignore', '.gitattributes') or k == '.md':
        st['docs'] += 1
    elif k in _MAGIC:
        with open(full, 'rb') as fh:
            head = fh.read(16)
        if any(head.startswith(x) for x in _MAGIC[k]):
            st['assets'] += 1
        else:
            hits.append((Finding(look, 0, 'unreviewed-file', 'MEDIUM', 'content does not match its image type'), ''))
    elif k in _SUF:
        with open(full, 'rb') as fh:
            data = fh.read()
        try:
            text = data.decode('utf-8')
        except UnicodeDecodeError:
            text = None
        if text is None or '\0' in text:
            hits.append((Finding(look, 0, 'unreviewed-file', 'MEDIUM', 'not valid UTF-8 text'), ''))
        else:
            st['files'] += 1
            scanned.add(look)
            hits.extend(_scan(look, text))
    else:
        hits.append((Finding(look, 0, 'unreviewed-file', 'MEDIUM', 'unknown file type'), ''))


_SKIP = ('.git', '.build', 'build', '.swiftpm', '__pycache__', '.DS_Store')
_REVIEWED_DIRS = ('Sources', 'Resources', 'scripts', 'security', 'Tests')


def _ignored(root, tracked):
    """Files on disk that git does not list. Only root-level build and tool folders are left out."""
    out = []
    for d, ds, fs in os.walk(root):
        top = Path(d) == root
        ds[:] = sorted(x for x in ds if x != '__pycache__' and not (top and x in ('.git', '.build', 'build', '.swiftpm')))
        rel = Path(d).relative_to(root)
        out += [(rel / x).as_posix() for x in fs + [x for x in ds if os.path.islink(os.path.join(d, x))] if x != '.DS_Store' and not (top and x == '.git')]
    return sorted(x for x in out if x not in tracked)


def _listing(root, ignored=None):
    if (root / '.git').exists():
        raw = subprocess.run(['git', '-C', str(root), '--no-replace-objects', 'ls-files', '-z', '--cached', '--others', '--exclude-standard'],
                             check=True, capture_output=True).stdout
        names = {os.fsdecode(x) for x in raw.split(b'\0') if x}
        if ignored is not None:
            ignored += _ignored(root, names)
        return [n for n in sorted(names) if os.path.lexists(root / n)]
    out = []
    for d, ds, fs in os.walk(root):
        ds[:] = sorted(x for x in ds if x not in ('.git', '.build', 'build'))
        rel = Path(d).relative_to(root)
        out += [(rel / f).as_posix() for f in fs] + [(rel / x).as_posix() for x in ds if os.path.islink(os.path.join(d, x))]
    return sorted(out)


def audit_tree(root, exceptions=EXCEPTIONS, stats=None):
    root, st, hits, scanned = Path(root), stats if stats is not None else Counter(), [], set()
    ign = []
    for rel in _listing(root, ign):
        _one(rel.rsplit('/', 1)[-1], str(root / rel), rel, hits, st, scanned)
    hits += [(Finding(x, 0, 'ignored-file', 'HIGH', 'file is on disk but ignored by git, so it is not reviewed with the repo'), '') for x in ign]
    out, used = _apply(hits, exceptions, scanned, True)
    st['used'] += used
    return sorted(out)


# ---------------------------------------------------------------- app bundle
APP_MAP = {'Contents/Resources/intro.html': 'Resources/intro/intro.html', 'Contents/Info.plist': 'Resources/Info.plist'}
BSYM = re.compile(r'_(?:socket|connect|getaddrinfo|gethostbyname\w*|gethostbyaddr|sendto|recvfrom|sendmsg|recvmsg|bind|listen|accept|res_\w+|nw_\w+|CFHost\w*|CFSocket\w*|CFHTTP\w*|CFReadStreamCreateForHTTP\w*|'
                  r'CFReadStreamCreateForStreamedHTTP\w*|SCNetworkReachability\w*|DNSService\w*|OBJC_CLASS_\$_(?:NSURLSession|NSURLConnection|NSURLDownload|NWE|NW[A-Z]|NSNetService|CKContainer)\w*)\Z|\$s\d+(?:Network|CloudKit)|URLSession|NWConnection|NWListener')


def _run(*a):
    return subprocess.run(a, check=True, capture_output=True).stdout


# Apple CMS hash-agility v1 attribute containing one 20-byte CDHash.
_HASH_ATTR = bytes.fromhex('3082012906092a864886f7636409013182011a04820116')


def _verified_dtd_offset(exe, data):
    # Unknown layouts (including universal binaries) remain findings.
    if not data.startswith(bytes.fromhex('cffaedfe')) or data.count(_HASH_ATTR) != 1:
        return None
    try:
        loads = _run('/usr/bin/otool', '-l', str(exe))
        bounds = re.findall(rb'cmd LC_CODE_SIGNATURE\s+cmdsize 16\s+dataoff (\d+)\s+datasize (\d+)', loads)
        if len(bounds) != 1:
            return None
        start, size = map(int, bounds[0])
        pos = data.index(_HASH_ATTR)
        if not (start <= pos and start + size == len(data)):
            return None
        _run('/usr/bin/codesign', '--verify', '--strict', str(exe))
        info = subprocess.run(['/usr/bin/codesign', '-dv', '--verbose=4', str(exe)],
                              check=True, capture_output=True).stderr
        hashes = re.findall(rb'(?m)^CDHash=([0-9a-f]{40})$', info)
        if len(hashes) != 1 or Path(exe).read_bytes() != data:
            return None
        xml = plistlib.dumps({'cdhashes': [bytes.fromhex(hashes[0].decode())]})
        if len(xml) == 278 and data.startswith(_HASH_ATTR + xml, pos):
            return pos + len(_HASH_ATTR) + xml.index(APPLE_DTD.encode())
    except (OSError, subprocess.SubprocessError, ValueError):
        pass
    return None


def _binary(exe, disp):
    out = []
    for s in sorted({x for x in _run('nm', '-u', '-j', str(exe)).decode('utf-8', 'replace').split('\n') if x and ' ' not in x}):
        if BSYM.search(s):
            out.append((Finding(disp, 0, 'binary-symbol', 'HIGH', 'executable imports network symbol ' + s), ''))
    for ln in _run('otool', '-L', str(exe)).decode('utf-8', 'replace').split('\n'):
        if ln.startswith('\t'):
            lib = ln.strip().rsplit(' (', 1)[0]
            if not lib.startswith(('/System/Library/Frameworks/', '/usr/lib/')) or re.search(r'network|cloudkit|multipeer', lib, I):
                out.append((Finding(disp, 0, 'binary-library', 'HIGH', 'executable links ' + lib), ''))
    data = Path(exe).read_bytes()
    dtd = _verified_dtd_offset(exe, data) if APPLE_DTD.encode() in data else None
    n = sum(1 for match in re.finditer(rb'(?i)\b(?:https?|wss?)://[\x21-\x7e]*', data)
            if match.start() != dtd and match.group().decode('latin-1').lower().rstrip('/')
            not in {x.rstrip('/') for x in NAMESPACES})
    if n:
        out.append((Finding(disp, 0, 'binary-url', 'HIGH', '%d remote URL string(s) in the executable' % n), ''))
    return out


def audit_app(app, exceptions=EXCEPTIONS, stats=None):
    app, st, hits, scanned, disp = Path(app), stats if stats is not None else Counter(), [], set(), {}
    if not (app / 'Contents/Info.plist').is_file():
        raise FileNotFoundError()
    exe = 'Contents/MacOS/' + plistlib.loads((app / 'Contents/Info.plist').read_bytes())['CFBundleExecutable']
    if not (app / exe).is_file():
        raise FileNotFoundError()
    for d, ds, fs in os.walk(app):
        names = sorted(fs) + [x for x in sorted(ds) if os.path.islink(os.path.join(d, x))]
        for f in names:
            rel = (Path(d) / f).relative_to(app).as_posix()
            if rel in ('Contents/_CodeSignature/CodeResources', 'Contents/PkgInfo'):
                continue
            show = app.name + '/' + rel
            if rel == exe and not os.path.islink(app / rel):
                st['files'] += 1
                hits += _binary(app / rel, show)
                continue
            look = APP_MAP.get(rel, rel)
            disp[look] = show
            _one(f, str(app / rel), look, hits, st, scanned)
    ent = _run('codesign', '-d', '--entitlements', '-', '--xml', str(app)).decode('utf-8')
    hits += _scan(app.name + '/(entitlements).plist', ent)
    out, used = _apply(hits, exceptions, scanned)
    st['used'] += used
    return sorted(f._replace(path=disp.get(f.path, f.path)) for f in out)


def main(argv=None):
    ap = argparse.ArgumentParser(description='Offline network-behaviour release gate.')
    ap.add_argument('--root', type=Path, default=ROOT)
    ap.add_argument('--app', type=Path)
    a = ap.parse_args(argv)
    st, found, bad = Counter(), [], False
    for fn, arg in [(audit_tree, a.root)] + ([(audit_app, a.app)] if a.app else []):
        try:
            found += fn(arg, stats=st)
        except Exception as e:
            print('INCOMPLETE', type(e).__name__)
            bad = True
    for f in sorted(found):
        print('BLOCK %s %s:%d %s - %s' % (f.risk, f.path, f.line, f.rule, f.reason))
    print('files scanned %d, documentation skipped %d, binary assets skipped %d, exceptions used %d, findings %d%s' % (
        st['files'], st['docs'], st['assets'], st['used'], len(found), ', INCOMPLETE' if bad else ''))
    return 2 if bad else 1 if found else 0


E = Exception_
EXCEPTIONS.extend([
    E('security/test_network_audit.py', 'net-tool',
      "for sch in ('tcp', 'udp', 'smb', 'sf" "tp', 'rtsp'):", 1,
      'Test fixture: scheme names looped to check that remote-url flags each scheme; the strings are never executed or used as commands.'),
    E('Resources/intro/intro.html', 'js-dynamic',
      'sha256:d2e978bc4e6b60013ff8fae257181392e4b0e28cc8e318447a505b87cd03936e', 1,
      "The film's single fixed innerHTML template: a static SVG assembled from the film's own constants and numbers (no network data, no user input, no URLs). Keyed to the sha256 of the whole statement, so any edit to the template is a new finding."),
    E('Resources/intro/intro.html', 'js-fetch',
      '.mimeType,o=this.responseType;fetch(s).then((e=>{if(200===e.statu', 1,
      "Vendored three.js (WebGLRenderer/FileLoader), compiled into the intro film. fetch() lives in FileLoader/ImageBitmapLoader.load, which the film never calls (it creates no loader or texture from a URL); CSP connect-src 'none' would block it anyway."),
    E('Resources/intro/intro.html', 'js-fetch',
      'arn("THREE.ImageBitmapLoader: fetch() not supported."),this.optio', 1,
      "Vendored three.js (WebGLRenderer/FileLoader), compiled into the intro film. Only a console.warn message string in ImageBitmapLoader; no loader is created and CSP connect-src 'none' blocks fetch anyway."),
    E('Resources/intro/intro.html', 'js-fetch',
      'new Response(l)}throw new Bd(`fetch for "${e.url}" responded with', 1,
      "Vendored three.js (WebGLRenderer/FileLoader), compiled into the intro film. Text of the Error thrown inside FileLoader.load; that code path is never run (the film creates no loader) and CSP connect-src 'none' blocks it anyway."),
    E('Resources/intro/intro.html', 'js-fetch',
      'ported."),"undefined"==typeof fetch&&console.warn("THREE.ImageBit', 1,
      "Vendored three.js (WebGLRenderer/FileLoader), compiled into the intro film. typeof feature test in the ImageBitmapLoader constructor; no request is made, the film creates no ImageBitmapLoader and CSP connect-src 'none' blocks fetch anyway."),
    E('Resources/intro/intro.html', 'js-fetch',
      'rs=this.requestHeader;const o=fetch(t,a).then((function(t){return', 1,
      "Vendored three.js (WebGLRenderer/FileLoader), compiled into the intro film. fetch() lives in FileLoader/ImageBitmapLoader.load, which the film never calls (it creates no loader or texture from a URL); CSP connect-src 'none' would block it anyway."),
    E('Resources/intro/intro.html', 'js-image-src',
      'igin),r.manager.itemStart(t),a.src=t,a}}class Gd extends Od{const', 1,
      'Vendored three.js (WebGLRenderer/FileLoader), compiled into the intro film. ImageLoader assigns img.src for URL textures; the film loads no textures, and CSP img-src data: blocks any non-data source.'),
    E('Resources/intro/intro.html', 'remote-url',
      '^\\//.test(t)&&(e=e.replace(/(^https?:\\/\\/[^\\/]+).*/i,"$1")),/^(https?:)?\\', 1,
      'Vendored three.js (WebGLRenderer/FileLoader), compiled into the intro film. Regular expressions in LoaderUtils.resolveURL that test whether a path starts with http(s); no URL is built or requested and the film never calls it.'),
    E('Resources/intro/intro.html', 'remote-url',
      'rding to the following guide: https:' '//discourse.threejs.org/t/updates-to-lighting-in-three-js-r155/53733."),this._useLegacyLights=t}}cl', 1,
      'Vendored three.js (WebGLRenderer/FileLoader), compiled into the intro film. URL appears only inside a deprecation console.warn message string; it is never fetched or navigated.'),
    E('Resources/intro/intro.html', 'remote-url',
      'rding to the following guide: https:' '//discourse.threejs.org/t/updates-to-lighting-in-three-js-r155/53733."),this._useLegacyLights}set u', 1,
      'Vendored three.js (WebGLRenderer/FileLoader), compiled into the intro film. URL appears only inside a deprecation console.warn message string; it is never fetched or navigated.'),
    E('Resources/intro/intro.html', 'remote-url',
      'ring"!=typeof t||""===t?"":(/^https?:\\/\\//i.test(e)&&/^\\//.test(t)&&(e=e.replace', 1,
      'Vendored three.js (WebGLRenderer/FileLoader), compiled into the intro film. Regular expressions in LoaderUtils.resolveURL that test whether a path starts with http(s); no URL is built or requested and the film never calls it.'),
    E('Sources/Tunluk/Bench.swift', 'process',
      'let process = Process()', 2,
      'Benchmark harness compiled only under tunluk_dev (whole file is inside #if tunluk_dev): spawns the bundled TunlukBenchTarget helper; absent from release builds.'),
    E('Sources/Tunluk/Bench.swift', 'process-args',
      'process.arguments = ["--windows", String(count), "--lifetime", "3600"] + (slow ? ["--stall-ms", "30", "--stall-every-ms", "100"] : [])', 1,
      'Benchmark harness compiled only under tunluk_dev (whole file is inside #if tunluk_dev): spawns the bundled TunlukBenchTarget helper; absent from release builds.'),
    E('Sources/Tunluk/Bench.swift', 'process-args',
      'process.arguments = ["--windows", String(count), "--lifetime", "3600"] + helperExtraArgs', 1,
      'Benchmark harness compiled only under tunluk_dev (whole file is inside #if tunluk_dev): spawns the bundled TunlukBenchTarget helper; absent from release builds.'),
    E('Sources/Tunluk/Bench.swift', 'process-path',
      'process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TunlukBenchTarget")', 2,
      'Benchmark harness compiled only under tunluk_dev (whole file is inside #if tunluk_dev): spawns the bundled TunlukBenchTarget helper; absent from release builds.'),
    E('Sources/Tunluk/PlacementAssistController.swift', 'dynamic-url',
      'let browserBundles = Set(NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https:")!)', 1,
      'Scheme only, no host. Passed to NSWorkspace.urlsForApplications(toOpen:), a local LaunchServices lookup of installed browsers (used to tell browsers from other apps); never opened or loaded.'),
    E('Sources/Tunluk/PlacementAssistController.swift', 'url-scheme',
      'let browserBundles = Set(NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https:")!)', 1,
      'Scheme only, no host. Passed to NSWorkspace.urlsForApplications(toOpen:), a local LaunchServices lookup of installed browsers (used to tell browsers from other apps); never opened or loaded.'),
    E('.github/ISSUE_TEMPLATE/config.yml', 'remote-url',
      'url: htt' 'ps://github.com/jackal53/Tunluk/discussions', 1,
      'Contact link shown by the GitHub issue chooser (GitHub renders it in the browser); nothing in the app or in CI fetches it.'),
    E('Sources/Tunluk/MiddleScrollController.swift', 'dynamic-url',
      'guard let web = URL(string: "https:") else { return false }', 1,
      'Scheme only, no host. Passed to NSWorkspace.urlsForApplications(toOpen:), a local LaunchServices lookup of installed browsers; never opened or loaded.'),
    E('Sources/Tunluk/MiddleScrollController.swift', 'url-scheme',
      'guard let web = URL(string: "https:") else { return false }', 1,
      'Scheme only, no host. Passed to NSWorkspace.urlsForApplications(toOpen:), a local LaunchServices lookup of installed browsers; never opened or loaded.'),
    E('Sources/Tunluk/OnboardingWindow.swift', 'process',
      'let process = Process()', 1,
      'ffmpeg fallback for rendering the onboarding video; inside #if tunluk_dev (lines 110-230), so not compiled into release builds.'),
    E('Sources/Tunluk/OnboardingWindow.swift', 'process-args',
      'process.arguments = ["-hide_banner", "-loglevel", "error", "-y", "-f", "rawvideo", "-pixel_format", "rgba", "-video_size", "1520x1184", "-framerate", "30", "-i", "pipe:0", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "18", url.path]', 1,
      'ffmpeg fallback for rendering the onboarding video; inside #if tunluk_dev (lines 110-230), so not compiled into release builds.'),
    E('Sources/Tunluk/OnboardingWindow.swift', 'process-path',
      'process.executableURL = URL(fileURLWithPath: executable)', 1,
      'ffmpeg fallback for rendering the onboarding video; inside #if tunluk_dev (lines 110-230), so not compiled into release builds.'),
    E('Sources/Tunluk/OnboardingWindow.swift', 'unreviewed-module',
      'import WebKit', 1,
      'WebKit hosts the bundled intro film; the page is a local file, loaded with a non-persistent data store, and the navigation delegate cancels everything except that file.'),
    E('Sources/Tunluk/OnboardingWindow.swift', 'url-load',
      '.flatMap(NSImage.init(contentsOf:))', 1,
      'Loads the app logo through NSImage.init(contentsOf:) from a local file URL only: Bundle.main Logo.png or, in a development run, Resources/icon/tunluk-icon.png under the current directory. Never a remote URL.'),
    E('Sources/Tunluk/OnboardingWindow.swift', 'webkit',
      'if let url = Self.url { web.loadFileURL(url, allowingReadAccessTo: url) }', 1,
      'Loads the bundled intro.html as a file URL (read access limited to that file); no remote request is made.'),
    E('Sources/Tunluk/OnboardingWindow.swift', 'webkit',
      'let web = WKWebView(frame: .zero, configuration: config)', 1,
      "Constructs the only WKWebView, with websiteDataStore = .nonPersistent(); the navigation delegate cancels every navigation except the bundled intro.html file, and the page has CSP default-src 'none'."),
    E('Sources/Tunluk/PermissionHelper.swift', 'dynamic-url',
      'if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\\(pane)") {', 1,
      'Builds a constant x-apple.systempreferences: URL (the Privacy pane of System Settings, with a fixed pane name); not a network URL.'),
    E('Sources/Tunluk/PermissionHelper.swift', 'external-open',
      'NSWorkspace.shared.open(url)', 1,
      'Reopens an already running app from its own local bundleURL (NSRunningApplication.bundleURL) to switch to its Space; no web URL is opened.'),
    E('Sources/Tunluk/PermissionHelper.swift', 'process',
      'let process = Process()', 1,
      'Relaunch helper: /bin/sh waits for this process to exit and reopens the app bundle after a permission grant.'),
    E('Sources/Tunluk/PermissionHelper.swift', 'process-args',
      'process.arguments = ["-c", "while kill -0 \\"$2\\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \\"$1\\"", "tunluk-relaunch", Bundle.main.bundleURL.path, String(ProcessInfo.processInfo.processIdentifier)]', 1,
      "Fixed command: sh -c loops until this pid exits, then /usr/bin/open on the app's own bundle path (passed as an argument, never interpolated); no network."),
    E('Sources/Tunluk/PermissionHelper.swift', 'process-path',
      'process.executableURL = URL(fileURLWithPath: "/bin/sh")', 1,
      "Fixed command: sh -c loops until this pid exits, then /usr/bin/open on the app's own bundle path (passed as an argument, never interpolated); no network."),
    E('Sources/Tunluk/PermissionHelper.swift', 'url-load',
      'return NSImage(contentsOf: reviewIcon) ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)', 1,
      'reviewIcon is a file URL (current directory + Resources/AppIcon.icns) used only when running outside an .app bundle; never a remote URL.'),
    E('Sources/Tunluk/SettingsWindow.swift', 'url-load',
      '.flatMap(NSImage.init(contentsOf:))', 1,
      'Loads the app logo through NSImage.init(contentsOf:) from a local file URL only: Bundle.main Logo.png or, in a development run, Resources/icon/tunluk-icon.png under the current directory. Never a remote URL.'),
    E('Sources/Tunluk/System.swift', 'dynamic-url',
      'if let url = URL(string: s) { NSWorkspace.shared.open(url) }', 1,
      'private open(_:) is called only with the constant x-apple.systempreferences:com.apple.Desktop-Settings.extension string, which opens a System Settings pane; no web URL.'),
    E('Sources/Tunluk/System.swift', 'external-open',
      'if let url = URL(string: s) { NSWorkspace.shared.open(url) }', 1,
      'Reopens an already running app from its own local bundleURL (NSRunningApplication.bundleURL) to switch to its Space; no web URL is opened.'),
    E('Sources/Tunluk/Uninstaller.swift', 'process',
      'let p = Process()', 1,
      "ResetRunner starts /usr/bin/tccutil (the only executable UninstallFlow passes) to reset this app's own TCC permissions; local, no network."),
    E('Sources/Tunluk/Uninstaller.swift', 'process-args',
      'p.arguments = arguments', 1,
      'Arguments come from UninstallFlow only: ["reset", service, bundle id] for /usr/bin/tccutil, a local TCC permission reset; no network.'),
    E('Sources/Tunluk/Uninstaller.swift', 'process-path',
      'p.executableURL = URL(fileURLWithPath: executable)', 1,
      "ResetRunner is only used by UninstallFlow, which always passes /usr/bin/tccutil; it resets this app's own TCC permissions locally, no network."),
    E('Sources/Tunluk/WindowSwitcherWindows.swift', 'external-open',
      'NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in', 1,
      'Reopens an already running app from its own local bundleURL (NSRunningApplication.bundleURL) to switch to its Space; no web URL is opened.'),
    E('Sources/TunlukCore/UninstallFlow.swift', 'process-args',
      'runner.run(executable: "/usr/bin/tccutil", arguments: ["reset", service.rawValue, id], timeout: 3)', 1,
      "Fixed call: /usr/bin/tccutil reset <service> <this app's bundle id>; a local TCC permission reset, no network."),
    E('Sources/TunlukCore/UninstallFlow.swift', 'process-path',
      'runner.run(executable: "/usr/bin/tccutil", arguments: ["reset", service.rawValue, id], timeout: 3)', 1,
      "Fixed call: /usr/bin/tccutil reset <service> <this app's bundle id>; a local TCC permission reset, no network."),
    E('scripts/make_app_icon_from_png.swift', 'process',
      'let p = Process()', 1,
      'Developer tool run by hand: runs /usr/bin/iconutil -c icns on a local iconset to write Resources/AppIcon.icns; not part of the app.'),
    E('scripts/make_app_icon_from_png.swift', 'process-args',
      'p.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]', 1,
      'Developer tool run by hand: runs /usr/bin/iconutil -c icns on a local iconset to write Resources/AppIcon.icns; not part of the app.'),
    E('scripts/make_app_icon_from_png.swift', 'process-path',
      'p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")', 1,
      'Developer tool run by hand: runs /usr/bin/iconutil -c icns on a local iconset to write Resources/AppIcon.icns; not part of the app.'),
    E('scripts/make_app_icon_from_png.swift', 'url-load',
      'guard let rep = NSBitmapImageRep(data: try Data(contentsOf: source)), let cg = rep.cgImage else {', 1,
      "Developer tool run by hand on the developer's Mac: reads the local file Resources/icon/tunluk-icon.png; not part of the app."),
    E('scripts/make_dmg_background.swift', 'process',
      'let tiff = Process()', 1,
      'Developer tool run by hand: runs /usr/bin/tiffutil -cathidpicheck on two local PNGs to write background.tiff; not part of the app.'),
    E('scripts/make_dmg_background.swift', 'process-args',
      'tiff.arguments = ["-cathidpicheck", output.appendingPathComponent("background.png").path, output.appendingPathComponent("background@2x.png").path, "-out", output.appendingPathComponent("background.tiff").path]', 1,
      'Developer tool run by hand: runs /usr/bin/tiffutil -cathidpicheck on two local PNGs to write background.tiff; not part of the app.'),
    E('scripts/make_dmg_background.swift', 'process-path',
      'tiff.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")', 1,
      'Developer tool run by hand: runs /usr/bin/tiffutil -cathidpicheck on two local PNGs to write background.tiff; not part of the app.'),
    E('scripts/public_check.sh', 'shell-apple-service',
      'xcrun stapler validate "$1" >/dev/null', 1,
      "Release tooling run by hand on the developer's Mac against the finished DMG (xcrun stapler validate); never part of the app or its build output."),
])

if __name__ == '__main__':
    raise SystemExit(main())
