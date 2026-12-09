// Bridging header: the small C API Swift uses to run the embedded Python (see PythonRuntime.swift).
#ifndef ShelfPython_h
#define ShelfPython_h

/// Starts the interpreter. `home` is the app's bundled `python` folder; `path` is prepended to sys.path.
/// Returns NULL on success, else an error message to free with `shelf_py_free`.
char *shelf_py_start(const char *home, const char *path);

/// Calls `module.function(argument)` with a str argument and returns `str(result)`.
/// A Python exception comes back as `{"error": "..."}`. Free the result with `shelf_py_free`.
char *shelf_py_call(const char *module, const char *function, const char *argument);

void shelf_py_free(char *string);

#endif
