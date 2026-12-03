// Exposes a small, explicit API to the UI. The UI has no Node.js access and never sees the API key.
const { contextBridge, ipcRenderer } = require('electron');

const call = (name) => (...args) => ipcRenderer.invoke(name, ...args);

contextBridge.exposeInMainWorld('momentum', {
  platform: process.platform,
  loadData: call('data:load'),
  saveData: call('data:save'),
  showDataFolder: call('data:showFolder'),
  exportData: call('data:export'),
  importData: call('data:import'),
  saveAttachments: call('attach:save'),
  attachmentURL: call('attach:url'),
  deleteAttachments: call('attach:delete'),
  hasKey: call('key:has'),
  keyFromEnv: call('key:fromEnv'),
  setKey: call('key:set'),
  removeKey: call('key:remove'),
  resolveModel: call('gemini:resolveModel'),
  generate: call('gemini:generate'),
  listModels: call('gemini:listModels'),
  getUsage: call('usage:get'),
  resetUsage: call('usage:reset'),
  openExternal: call('open:external'),
  requestAttention: call('window:attention'),
  onUsageChanged: (fn) => ipcRenderer.on('usage-changed', () => fn()),
  onMenu: (fn) => ipcRenderer.on('menu', (_e, what) => fn(what)),
});
