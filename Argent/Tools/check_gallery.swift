import Foundation
import AppKit
import WebKit

enum Failure: Error { case page(String) }
@main @MainActor
struct Proof {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                guard CommandLine.arguments.count == 3 else {
                    throw Failure.page("check_gallery Index.html outputFolder")
                }
                let file = URL(filePath: CommandLine.arguments[1]).standardizedFileURL
                let out = URL(filePath: CommandLine.arguments[2], directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                for (w, h) in [(1440, 960), (390, 844), (320, 690)] {
                    try await inspect(file, out, w, h)
                }
                exit(0)
            } catch {
                print(error)
                exit(1)
            }
        }
        app.run()
    }
    static func inspect(_ file: URL, _ out: URL, _ width: Int, _ height: Int) async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: height), configuration: config)
        view.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
        for _ in 0..<400 {
            try await Task.sleep(nanoseconds: 50_000_000)
            if !view.isLoading && view.url != nil { break }
        }
        func capture(_ label: String) async throws {
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = NSNumber(value: width)
            let image = try await view.takeSnapshot(configuration: config)
            guard let d = image.tiffRepresentation, let bmp = NSBitmapImageRep(data: d),
                let encoded = bmp.representation(using: .png, properties: [:])
            else { throw Failure.page("png") }
            try encoded.write(to: out.appending(path: "\(width)-\(label).png"))
        }
        func perform(_ script: String) async throws -> Any? {
            try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        }
        let layout = try await perform(
            """
            if(!document.querySelector('#title')) throw Error('navigation');
            await document.querySelector('#view').decode();
            const rect=document.getElementById("stage").getBoundingClientRect();
            if(document.querySelectorAll('#strip button').length===0)throw Error('empty');
            if(document.documentElement.scrollWidth>innerWidth+1)throw Error('overflow '+document.documentElement.scrollWidth+' > '+innerWidth);
            return [document.title,innerWidth,innerHeight,rect.width,rect.height,document.getElementById("title").textContent];
            """)
        print(layout ?? "empty")
        try await capture("cover")
        let info =
            try await perform(
                """
                const data=JSON.parse(document.querySelector('#data').textContent);
                const byId=id=>document.getElementById(id);
                async function ready(img){
                    await img.decode();
                    if(!img.naturalWidth)throw Error(img.src);
                }
                for(const [i,element] of [...byId("strip").children].entries()){
                    element.click();
                    if(byId('title').textContent!==data.stills[i].title)throw Error('label');
                    for(const device of (data.stills[i].ios?['mac','ios']:['mac'])){
                        byId(device).click();
                        await ready(byId('view'));
                        if(byId(device).getAttribute('aria-pressed')!=='true')throw Error(device);
                    }
                }
                byId('next').click();
                if(byId('title').textContent!==data.stills[0].title)throw Error('wrap');
                byId('prev').click();
                if(byId('title').textContent!==data.stills.at(-1).title)throw Error('wrap back');
                await ready(byId('view'));
                return [data.stills.length,byId("choices").childElementCount,data.movies.length,data.bench.length];
                """) as? [Int] ?? []
        print(info)
        try await capture("phone")
        if info.count != 4 { throw Failure.page("script") }
        if info[1] > 0 {
            _ = try await perform(
                """
                const byId=id=>document.getElementById(id);
                for(const b of byId("choices").children){
                    b.click();
                    await Promise.all([byId('leftSide').decode(),byId('rightSide').decode()]);
                    byId('scrub').value='78';
                    byId('scrub').dispatchEvent(new Event('input'));
                    if(byId('split').style.getPropertyValue('--section')!=='78%')throw Error('slider');
                }
                byId("choices").children[0].click();
                await Promise.all([byId('leftSide').decode(),byId('rightSide').decode()]);
                byId('light').scrollIntoView();
                return true;
                """)
            try await capture("light")
        }
        if info[3] > 0 {
            _ = try await perform(
                """
                const block=document.getElementById("box");
                await Promise.all([...block.querySelectorAll("img")].map(x=>x.decode()));
                block.scrollIntoView();
                return true;
                """)
            try await capture("bench")
        }
        if info[2] > 0 {
            let films = try await perform(
                """
                const result=[];
                for(const clip of document.querySelectorAll("video")){
                    await new Promise((ok,no)=>{
                        if(clip.readyState>=2){ok();return}
                        const timer=setTimeout(()=>no(Error('video timed out')),15000);
                        clip.onloadeddata=()=>{clearTimeout(timer);ok()};
                        clip.onerror=()=>no(Error('video '+clip.error?.message));
                        clip.preload='auto';clip.load();
                    });
                    result.push([clip.videoWidth,clip.videoHeight,clip.duration]);
                }
                document.getElementById("movies").scrollIntoView();
                return result;
                """)
            print(films ?? "no movie metadata")
            try await capture("film")
        }
    }
}
