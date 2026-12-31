'use strict'
// Before anything is drawn: light or dark, if somebody chose one in this browser. Nothing else is kept there.
try { document.documentElement.dataset.theme = localStorage.getItem('look') || 'auto' } catch { document.documentElement.dataset.theme = 'auto' }
