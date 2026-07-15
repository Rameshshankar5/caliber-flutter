package tech.dreamspace.caliber

import cl.puntito.simple_pip_mode.PipCallbackHelperActivityWrapper

// Extends the plugin's wrapper so Picture-in-Picture enter/exit callbacks reach
// Dart. The wrapper is itself a FlutterActivity, so nothing else changes.
class MainActivity : PipCallbackHelperActivityWrapper()
