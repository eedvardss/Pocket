import Cocoa

class AppDelegate:NSObject,NSApplicationDelegate {
    let keyboardLock=KeyboardLock()
    let lyrics=PocketLyrics()
    var item:NSStatusItem!;var panels=[String:Panel]();var running=Set<String>();let menu=NSMenu()
    func applicationDidFinishLaunching(_ notification:Notification){
        NSApp.setActivationPolicy(.accessory);installEditingMenu();menu.autoenablesItems=false;item=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        item.button?.image=NSImage(systemSymbolName:"square.stack.3d.up",accessibilityDescription:"Pocket");item.button?.toolTip="Pocket"
        for (title,action) in [("Download",#selector(download)),("Blackout",#selector(blackout)),("Convert",#selector(convert)),("Sketch",#selector(sketch)),("Lyrics",#selector(toggleLyrics))]{let m=NSMenuItem(title:title,action:action,keyEquivalent:"");m.target=self;menu.addItem(m)}
        menu.addItem(.separator())
        let lock=NSMenuItem(title:"Lock Keyboard",action:#selector(lockKeyboard),keyEquivalent:"");lock.target=self;menu.addItem(lock)
        menu.addItem(.separator())
        for (title,action) in [("Organise Downloads",#selector(downloads)),("Sort Notes",#selector(notes))]{let m=NSMenuItem(title:title,action:action,keyEquivalent:"");m.target=self;menu.addItem(m)}
        menu.addItem(.separator());let quit=NSMenuItem(title:"Quit Pocket",action:#selector(quit),keyEquivalent:"q");quit.target=self;menu.addItem(quit);item.menu=menu
        if CommandLine.arguments.contains("--lyrics"){toggleLyrics()};if CommandLine.arguments.contains("--sketch"){sketch()};if CommandLine.arguments.contains("--blackout"){blackout()};if CommandLine.arguments.contains("--convert"){convert()};if CommandLine.arguments.contains("--download"){download()}
    }
    func installEditingMenu(){
        let main=NSMenu()
        let appItem=NSMenuItem();let appMenu=NSMenu();appMenu.addItem(withTitle:"Quit Pocket",action:#selector(quit),keyEquivalent:"q").target=self;appItem.submenu=appMenu;main.addItem(appItem)
        let editItem=NSMenuItem(title:"Edit",action:nil,keyEquivalent:"");let edit=NSMenu(title:"Edit")
        for (title,action,key) in [("Undo","undo:","z"),("Redo","redo:","Z"),("Cut","cut:","x"),("Copy","copy:","c"),("Paste","paste:","v"),("Select All","selectAll:","a")]{edit.addItem(withTitle:title,action:Selector(action),keyEquivalent:key)}
        editItem.submenu=edit;main.addItem(editItem);NSApp.mainMenu=main
    }
    func show(_ key:String,_ make:()->Panel){if panels[key]==nil{panels[key]=make()};panels[key]?.present()}
    @objc func download(){show("download"){DownloadPanel()}}
    @objc func blackout(){show("blackout"){BlackoutPanel()}}
    @objc func convert(){show("convert"){ConvertPanel()}}
    @objc func sketch(){show("sketch"){SketchPanel()}}
    @objc func toggleLyrics(){lyrics.toggle()}
    @objc func lockKeyboard(){keyboardLock.start()}
    @objc func downloads(){organise("downloads",title:"Organise Downloads")}
    @objc func notes(){organise("notes",title:"Sort Notes")}
    func organise(_ kind:String,title:String){guard !running.contains(kind) else{return};running.insert(kind);let m=menu.items.first{$0.title==title};m?.title=title+"…";m?.isEnabled=false
        worker("organize",["kind":kind]){r in self.running.remove(kind);m?.title=title;m?.isEnabled=true
            switch r{case .success(let d):self.item.button?.toolTip=d["message"] as? String ?? "Done";case .failure(let e):NSApp.activate(ignoringOtherApps:true);showError(e)}
        }
    }
    @objc func quit(){NSApp.terminate(nil)}
}
let app=NSApplication.shared
let delegate=AppDelegate();app.delegate=delegate;app.run()
