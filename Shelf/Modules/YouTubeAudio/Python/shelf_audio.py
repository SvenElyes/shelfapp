"""Python side of the YouTube Audio module.

Swift calls the public functions below through `PythonRuntime.call`: each takes one
JSON string and returns one JSON string. Errors come back as {"error": "..."}.

yt-dlp itself is not bundled: Swift downloads the release zip into Application Support
and passes its path to `load`, so it can be updated without rebuilding the app.

YouTube needs JavaScript to unlock its streams, and yt-dlp normally runs that in Deno
or Node as a separate process, which iOS doesn't allow. `JavaScriptCoreJCP` runs the
same solver script in Apple's JavaScriptCore instead, called through ctypes.
"""

import ctypes
import json
import sys
import traceback

_ytdlp = None
_cache_dir = None


def _reply(fn):
    def wrapper(arg):
        try:
            return json.dumps(fn(json.loads(arg) if arg else {}))
        except Exception as e:
            traceback.print_exc()
            return json.dumps({'error': f'{type(e).__name__}: {e}'})
    wrapper.__name__ = fn.__name__
    return wrapper


# region JavaScriptCore

class _JSC:
    """The few JavaScriptCore C functions needed to run a script and read a string back."""

    def __init__(self):
        lib = ctypes.CDLL('/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore')
        p = ctypes.c_void_p
        sigs = {
            'JSGlobalContextCreate': (p, [p]),
            'JSGlobalContextRelease': (None, [p]),
            'JSStringCreateWithUTF8CString': (p, [ctypes.c_char_p]),
            'JSStringRelease': (None, [p]),
            'JSStringGetMaximumUTF8CStringSize': (ctypes.c_size_t, [p]),
            'JSStringGetUTF8CString': (ctypes.c_size_t, [p, ctypes.c_char_p, ctypes.c_size_t]),
            'JSEvaluateScript': (p, [p, p, p, p, ctypes.c_int, ctypes.POINTER(p)]),
            'JSValueToStringCopy': (p, [p, p, ctypes.POINTER(p)]),
        }
        for name, (res, args) in sigs.items():
            f = getattr(lib, name)
            f.restype, f.argtypes = res, args
            setattr(self, name, f)

    def _string(self, js_string):
        size = self.JSStringGetMaximumUTF8CStringSize(js_string)
        buf = ctypes.create_string_buffer(size)
        self.JSStringGetUTF8CString(js_string, buf, size)
        return buf.value.decode('utf-8')

    def _to_string(self, ctx, value):
        exc = ctypes.c_void_p()
        s = self.JSValueToStringCopy(ctx, value, ctypes.byref(exc))
        try:
            return self._string(s)
        finally:
            self.JSStringRelease(s)

    def run(self, code):
        """Runs `code` in a fresh context and returns what it printed with console.log."""
        prelude = 'var __out = []; var console = {log: (...a) => __out.push(a.join(" ")),' \
                  ' warn: () => {}, error: () => {}, info: () => {}, debug: () => {}};\n'
        ctx = self.JSGlobalContextCreate(None)
        try:
            for part in (prelude + code, '__out.join("\\n")'):
                script = self.JSStringCreateWithUTF8CString(part.encode('utf-8'))
                exc = ctypes.c_void_p()
                try:
                    value = self.JSEvaluateScript(ctx, script, None, None, 1, ctypes.byref(exc))
                finally:
                    self.JSStringRelease(script)
                if exc.value:
                    raise RuntimeError(f'JavaScript error: {self._to_string(ctx, exc)}')
            return self._to_string(ctx, value)
        finally:
            self.JSGlobalContextRelease(ctx)


_jsc = None


def _run_js(code):
    global _jsc
    if _jsc is None:
        _jsc = _JSC()
    return _jsc.run(code)


def _register_jsc_provider():
    from yt_dlp.extractor.youtube.jsc._builtin.ejs import EJSBaseJCP
    from yt_dlp.extractor.youtube.jsc.provider import (
        JsChallengeProviderError,
        register_preference,
        register_provider,
    )
    from yt_dlp.extractor.youtube.pot._provider import BuiltinIEContentProvider
    from yt_dlp.utils._jsruntime import JsRuntimeInfo

    @register_provider
    class JavaScriptCoreJCP(EJSBaseJCP, BuiltinIEContentProvider):
        PROVIDER_NAME = 'javascriptcore'
        JS_RUNTIME_NAME = 'javascriptcore'

        @property
        def runtime_info(self):
            return JsRuntimeInfo(name='javascriptcore', path='', version='system', version_tuple=(1,))

        def _run_js_runtime(self, stdin, /):
            try:
                return _run_js(stdin)
            except Exception as e:
                raise JsChallengeProviderError(str(e)) from e

    @register_preference(JavaScriptCoreJCP)
    def preference(provider, requests):
        return 1000

# endregion


@_reply
def load(args):
    """args: {"ytdlp": path to the yt-dlp release zip, "cache": cache dir}"""
    global _ytdlp, _cache_dir
    _cache_dir = args['cache']
    if _ytdlp is None:
        sys.path.insert(0, args['ytdlp'])
        import yt_dlp
        _register_jsc_provider()
        _ytdlp = yt_dlp
    return _status({})


def _status(args):
    return {
        'python': sys.version.split()[0],
        'platform': sys.platform,
        'ytdlp': _ytdlp.version.__version__ if _ytdlp else None,
    }


status = _reply(_status)


def _options(**extra):
    opts = {
        'quiet': True,
        'no_warnings': False,
        'noprogress': True,
        'cachedir': _cache_dir,
        'js_runtimes': {},
        'remote_components': ['ejs:github'],  # solver script, hash-checked by yt-dlp, cached after the first download
        # stereo AAC first: plays everywhere on iOS, and the best m4a is sometimes 5.1
        'format': 'bestaudio[ext=m4a][audio_channels<=2]/bestaudio[ext=m4a]/bestaudio',
    }
    opts.update(extra)
    return opts


@_reply
def probe(args):
    """args: {"url": ...}. Looks a video up without downloading it."""
    with _ytdlp.YoutubeDL(_options()) as ydl:
        info = ydl.extract_info(args['url'], download=False)
    audio = [f for f in info.get('formats', []) if f.get('vcodec') == 'none' and f.get('url')]
    chosen = info.get('requested_formats') or [info]
    return {
        'id': info.get('id'),
        'title': info.get('title'),
        'uploader': info.get('uploader'),
        'duration': info.get('duration'),
        'chosen': [{'format_id': f.get('format_id'), 'ext': f.get('ext'), 'abr': f.get('abr')} for f in chosen],
        'audio_formats': [f.get('format_id') for f in audio],
    }


@_reply
def download(args):
    """args: {"url": ..., "dir": output folder}. Saves the audio as-is (usually .m4a) and returns its path."""
    opts = _options(outtmpl={'default': f"{args['dir']}/%(title).150B [%(id)s].%(ext)s"}, noplaylist=True)
    with _ytdlp.YoutubeDL(opts) as ydl:
        info = ydl.extract_info(args['url'], download=True)
        path = info.get('requested_downloads', [{}])[0].get('filepath') or ydl.prepare_filename(info)
    return {'title': info.get('title'), 'path': path}
