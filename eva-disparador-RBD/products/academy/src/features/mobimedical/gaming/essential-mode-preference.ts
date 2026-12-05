"use client";

import { useSyncExternalStore } from "react";

const storageKey = "mobimedical-gaming-essential-mode";
const changeEvent = "mobimedical-gaming-essential-mode-change";

function subscribe(callback: () => void) {
  window.addEventListener(changeEvent, callback);
  return () => window.removeEventListener(changeEvent, callback);
}

function getSnapshot() {
  return window.localStorage.getItem(storageKey) === "true";
}

export function useEssentialModePreference() {
  const essentialMode = useSyncExternalStore(subscribe, getSnapshot, () => false);
  function setEssentialMode(nextValue: boolean) {
    window.localStorage.setItem(storageKey, String(nextValue));
    window.dispatchEvent(new Event(changeEvent));
  }
  return { essentialMode, setEssentialMode };
}
