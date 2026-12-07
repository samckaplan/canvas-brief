"""canvas-brief: a local-first daily study briefing built from your Canvas data.

Design constraints, on purpose:
  * Runs entirely on this machine. No third-party service, no telemetry.
  * Talks to exactly one host: your school's Canvas instance.
  * Canvas access is READ-ONLY (the client refuses non-GET requests).
  * Document reading is READ-ONLY (files are opened in binary read mode only).
  * Credentials live in the macOS Keychain, never in this repository.
"""

__version__ = "0.1.0"
