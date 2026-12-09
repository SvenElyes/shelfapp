#include "ShelfPython.h"

#include <Python/Python.h>
#include <stdlib.h>
#include <string.h>

static char *status_error(const char *what, PyStatus status) {
    const char *msg = status.err_msg ? status.err_msg : "unknown error";
    size_t len = strlen(what) + strlen(msg) + 3;
    char *out = malloc(len);
    snprintf(out, len, "%s: %s", what, msg);
    return out;
}

char *shelf_py_start(const char *home, const char *path) {
    PyPreConfig preconfig;
    PyConfig config;
    PyStatus status;

    PyPreConfig_InitIsolatedConfig(&preconfig);
    preconfig.utf8_mode = 1;
    status = Py_PreInitialize(&preconfig);
    if (PyStatus_Exception(status)) return status_error("pre-initialize", status);

    PyConfig_InitIsolatedConfig(&config);
    config.install_signal_handlers = 0;
    config.write_bytecode = 0;      // the app bundle is read-only
    config.buffered_stdio = 0;
    config.use_system_logger = 1;   // print() and tracebacks go to the device log

    status = PyConfig_SetBytesString(&config, &config.home, home);
    if (PyStatus_Exception(status)) goto fail;
    status = Py_InitializeFromConfig(&config);
    if (PyStatus_Exception(status)) goto fail;
    PyConfig_Clear(&config);

    // Added after startup: setting module_search_paths beforehand skips Python's own path setup.
    PyObject *sys_path = PySys_GetObject("path");  // borrowed
    PyObject *entry = PyUnicode_FromString(path);
    if (!sys_path || !entry || PyList_Insert(sys_path, 0, entry) != 0) {
        Py_XDECREF(entry);
        PyErr_Clear();
        return strdup("initialize: couldn't add the app folder to sys.path");
    }
    Py_DECREF(entry);

    // Release the GIL; every call takes it again with PyGILState_Ensure.
    PyEval_SaveThread();
    return NULL;

fail:
    PyConfig_Clear(&config);
    return status_error("initialize", status);
}

static char *error_json(void) {
    PyObject *exc = PyErr_GetRaisedException();
    PyObject *text = exc ? PyObject_Str(exc) : NULL;
    PyObject *payload = Py_BuildValue("{s:O}", "error", text ? text : Py_None);
    PyObject *json = PyImport_ImportModule("json");
    PyObject *dumped = (json && payload) ? PyObject_CallMethod(json, "dumps", "O", payload) : NULL;
    const char *utf8 = dumped ? PyUnicode_AsUTF8(dumped) : NULL;
    char *out = strdup(utf8 ? utf8 : "{\"error\": \"Python call failed\"}");
    Py_XDECREF(dumped);
    Py_XDECREF(json);
    Py_XDECREF(payload);
    Py_XDECREF(text);
    Py_XDECREF(exc);
    PyErr_Clear();
    return out;
}

char *shelf_py_call(const char *module, const char *function, const char *argument) {
    PyGILState_STATE gil = PyGILState_Ensure();
    char *out = NULL;
    PyObject *mod = NULL, *fn = NULL, *arg = NULL, *result = NULL, *text = NULL;

    if (!(mod = PyImport_ImportModule(module))) goto done;
    if (!(fn = PyObject_GetAttrString(mod, function))) goto done;
    if (!(arg = PyUnicode_FromString(argument))) goto done;
    if (!(result = PyObject_CallOneArg(fn, arg))) goto done;
    if (!(text = PyObject_Str(result))) goto done;
    const char *utf8 = PyUnicode_AsUTF8(text);
    if (utf8) out = strdup(utf8);

done:
    if (!out) out = error_json();
    Py_XDECREF(text);
    Py_XDECREF(result);
    Py_XDECREF(arg);
    Py_XDECREF(fn);
    Py_XDECREF(mod);
    PyGILState_Release(gil);
    return out;
}

void shelf_py_free(char *string) {
    free(string);
}
