import React from 'react'
import { createRoot } from 'react-dom/client'
import { Tldraw } from '@tldraw/tldraw'
const send = value => window.webkit?.messageHandlers.sketch.postMessage(value)
let lastState = ''
function sync(app) {
  const state = {tool:app.currentTool.type, canUndo:app.canUndo, canRedo:app.canRedo,
    strokeSize:app.appState.currentStyle.size, selected:app.selectedIds.length, page:app.currentPageId,
    pages:Object.values(app.document.pages).map(p=>({id:p.id,name:p.name}))}
  const json=JSON.stringify(state)
  if(json!==lastState){lastState=json;send({state})}
}
function persist(app) {send({document:app.document});sync(app)}
window.sketchCommand = (command,value) => {
  const app=window.sketchApp
  if(!app)return
  switch(command){
    case 'tool':app.selectTool(value);break
    case 'undo':app.undo();break
    case 'redo':app.redo();break
    case 'delete':app.delete();break
    case 'color':app.style({color:value});break
    case 'size':app.style({size:value});break
    case 'zoomIn':app.zoomIn();break
    case 'zoomOut':app.zoomOut();break
    case 'fit':app.zoomToFit();break
    case 'page':app.changePage(value);break
    case 'newPage':app.createPage();break
    case 'image':app.openAsset();break
    case 'export':app.exportImage(value);break
  }
  sync(app)
}
createRoot(document.getElementById('root')).render(
  <div style={{position:'fixed',inset:0}}>
    <Tldraw autofocus showUI={false} darkMode={false}
      document={window.pocketSketchDocument} onPersist={persist} onChange={sync}
      onMount={app => {window.sketchApp=app;sync(app);send({ready:true})}}
    />
  </div>
)
