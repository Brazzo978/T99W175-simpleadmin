"use client";

import { useSyncExternalStore } from "react";

// Display units are a per-browser preference: nothing on the modem depends
// on them.
const STORAGE_KEY = "simpleadmin_units";

export interface UnitPreferences {
  tempUnit: "celsius" | "fahrenheit";
  distanceUnit: "km" | "miles";
}

const DEFAULTS: UnitPreferences = { tempUnit: "celsius", distanceUnit: "km" };

// The last value read, so every render does not parse it again and the
// snapshot keeps its identity while the stored text does not change.
let cachedRaw: string | null = null;
let cachedPrefs: UnitPreferences = DEFAULTS;

function readPrefs(): UnitPreferences {
  let raw: string | null;
  try {
    raw = localStorage.getItem(STORAGE_KEY);
  } catch {
    return DEFAULTS; // Private mode: keep the defaults.
  }
  if (raw === cachedRaw) return cachedPrefs;
  cachedRaw = raw;
  try {
    cachedPrefs = raw ? { ...DEFAULTS, ...JSON.parse(raw) } : DEFAULTS;
  } catch {
    cachedPrefs = DEFAULTS; // A corrupt value: keep the defaults.
  }
  return cachedPrefs;
}

// Another tab changing the preference updates this one too.
function subscribe(onChange: () => void) {
  window.addEventListener("storage", onChange);
  return () => window.removeEventListener("storage", onChange);
}

/** The defaults on the server and at hydration, then the stored value. */
export function useUnitPreferences(): UnitPreferences {
  return useSyncExternalStore(subscribe, readPrefs, () => DEFAULTS);
}
