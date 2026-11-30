import AppKit

/// Coherent whole-body pixel poses. All cells share one crop, scale and baseline;
/// no independently transformed body parts or blended ghost frames are drawn.
enum CompanionDrawing {
    static let names=["Miso":"miso","Black cat":"black-cat","Orange cat":"orange-cat","Golden dog":"golden-dog","Husky":"husky","Dragon":"dragon","Cow":"cow","Rabbit":"rabbit","Fox":"fox"]
    static var assetDirectory:URL? { didSet { cache.removeAll() } }
    struct Sheet { var frames:[NSImage];var maximum:CGSize }
    struct PixelAtlas { var cells:[CGImage];var frames:[CGImage];var sharedBounds:CGRect;var cellSize:CGSize;var muzzleReach:Double }
    private static var cache:[String:PixelAtlas]=[:]
    static func rig(_ animal:String)->PixelAtlas? {
        guard let key=names[animal] else{return nil}
        if let cached=cache[key] {return cached}
        let source: NSImage?
        if let directory = assetDirectory {
            let flat = directory.appendingPathComponent(key + "-pixel.png")
            let catalog = directory.appendingPathComponent("Companion-" + key + "-pixel.imageset/" + key + "-pixel.png")
            source = NSImage(contentsOf: FileManager.default.fileExists(atPath: flat.path) ? flat : catalog)
        } else { source = NSImage(named: "Companion-" + key + "-pixel") }
        guard let source, let cg=source.cgImage(forProposedRect:nil,context:nil,hints:nil) else{return nil}
        let w=Int(ceil(Double(cg.width)/4)),h=Int(ceil(Double(cg.height)/4))
        var cells:[CGImage]=[],cellBounds:[CGRect]=[]
        for i in 0..<16 {
            let left=Int((Double(i%4)*Double(cg.width)/4).rounded()),right=Int((Double(i%4+1)*Double(cg.width)/4).rounded())
            let top=Int((Double(i/4)*Double(cg.height)/4).rounded()),bottom=Int((Double(i/4+1)*Double(cg.height)/4).rounded())
            guard let raw=cg.cropping(to:CGRect(x:left,y:top,width:right-left,height:bottom-top)),let canvas=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return nil}
            canvas.interpolationQuality = .none
            canvas.draw(raw,in:CGRect(x:0,y:h-raw.height,width:raw.width,height:raw.height))
            guard let cell=canvas.makeImage() else{return nil}
            cells.append(cell)
            guard let bytes = canvas.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var minX=w,minY=h,maxX = -1,maxY = -1
            for y in 0..<h {
                let row = bytes.advanced(by: y * canvas.bytesPerRow)
                for x in 0..<w where row[x * 4 + 3] > 20 {
                    minX = min(minX, x); minY = min(minY, y)
                    maxX = max(maxX, x); maxY = max(maxY, y)
                }
            }
            guard maxX>=minX,maxY>=minY else{return nil}
            let bounds=CGRect(x:minX,y:minY,width:maxX-minX+1,height:maxY-minY+1)
            cellBounds.append(bounds)
        }
        // Atlas columns have different padding — some dragon frames shift more
        // than a fifth of a body width at a row break. Register the silhouette
        // center and each row's floor, preserving genuine lift inside a stride.
        let floor=cellBounds.prefix(8).map(\.maxY).max()!
        let rowFloors = (0..<4).map { row in cellBounds[(4 * row)..<(4 * row + 4)].map(\.maxY).max()! }
        let offsets = cellBounds.enumerated().map { i, box in
            CGPoint(x: (CGFloat(w) / 2 - box.midX).rounded(), y: floor - rowFloors[i / 4])
        }
        var union = CGRect.null
        for i in 0..<16 {union=union.union(cellBounds[i].offsetBy(dx:offsets[i].x,dy:offsets[i].y))}
        let bounds=union.insetBy(dx:-2,dy:-2).intersection(CGRect(x:0,y:0,width:w,height:h)).integral
        let registered=cells.enumerated().compactMap { i,cell -> CGImage? in
            guard let context=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return nil}
            context.interpolationQuality = .none;context.draw(cell,in:CGRect(x:offsets[i].x,y:-offsets[i].y,width:CGFloat(w),height:CGFloat(h)));return context.makeImage()
        }
        // Quantize once at decode to a coherent logical pixel grid. Every frame
        // uses the same resolution; animation rendering allocates no new images.
        let pixelScale=80/max(bounds.width,bounds.height)
        let pixelWidth=max(1,Int((bounds.width*pixelScale).rounded())),pixelHeight=max(1,Int((bounds.height*pixelScale).rounded()))
        let frames=registered.compactMap { cell -> CGImage? in
            guard let crop=cell.cropping(to:bounds),let pixels=CGContext(data:nil,width:pixelWidth,height:pixelHeight,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return nil}
            pixels.interpolationQuality = .none;pixels.draw(crop,in:CGRect(x:0,y:0,width:pixelWidth,height:pixelHeight));return pixels.makeImage()
        }
        guard frames.count==16 else{return nil}
        let crouch = bowlFrame(for: animal)
        // The mouth sits a few logical pixels inside the right-facing nose.
        let reach = (cellBounds[crouch].maxX + offsets[crouch].x - bounds.midX) / bounds.width - 0.035
        let atlas=PixelAtlas(cells:cells,frames:frames,sharedBounds:bounds,cellSize:CGSize(width:w,height:h),muzzleReach:reach);cache[key]=atlas;return atlas
    }
    private static func bowlFrame(for animal: String) -> Int {
        switch animal {
        case "Miso", "Black cat", "Orange cat", "Dragon": return 13
        default: return 12
        }
    }
    static func frameIndex(animal:String,motion m:CompanionMotion,reducedMotion:Bool=false,walkCycle:Double?=nil)->Int {
        let cat = animal == "Miso" || animal == "Black cat" || animal == "Orange cat"
        if reducedMotion {
            switch m.activity {
            case .sleep: return 14
            case .groom: return cat ? 11 : 12
            case .feed, .sip: return bowlFrame(for: animal)
            case .play: return animal == "Dragon" ? 8 : 9
            default: return 8
            }
        }
        let sleep=m.weight(.sleep)
        if sleep>0.12 || m.sleeping {
            if sleep<0.45 {return 12}
            if sleep<0.85 {return 13}
            return 14
        }
        if m.weight(.feed) + m.weight(.sip) > 0.5 {
            return bowlFrame(for: animal)
        }
        if animal=="Dragon" {return Int(m.flightPhase)%8}
        if abs(m.velocity)>0.002 || m.weight(.walk)>0.12 {
            let step = Int((walkCycle ?? m.gait/(2 * .pi))*8)%8
            return m.velocity * m.facing < 0 ? (8 - step) % 8 : step
        }
        if m.weight(.groom) > 0.48 { return cat ? 11 : 12 }
        if m.weight(.stretch) > 0.52 { return 12 }
        if m.weight(.play) + m.weight(.jump) > 0.48 {
            return m.jump > 0.29 ? (animal == "Rabbit" ? 6 : 4) : 8
        }
        let offset=Double((names[animal] ?? "").utf8.reduce(0){$0+Int($1)}%41)/10
        let blink=(m.total+offset).truncatingRemainder(dividingBy:5.3)
        if blink>4.98 && blink<5.10 {return 10}
        return m.weight(.look) > 0.55 ? 9 : 8
    }

    /// Whole-body lift is separate from the head and tail deformation. A paw on
    /// the floor has zero deformation even when the nose is at its lowest point.
    struct Pose {
        var height = 1.0
        var head = 0.0
        var tail = 0.0
        var lift = 0.0
    }
    static func pose(animal: String, motion m: CompanionMotion, reducedMotion: Bool) -> Pose {
        let bowlDip: Double
        switch animal {
        case "Miso", "Black cat", "Orange cat": bowlDip = 0.28
        case "Dragon": bowlDip = 0.23
        case "Cow": bowlDip = 0.14
        default: bowlDip = 0.065
        }
        if reducedMotion {
            var still = Pose()
            if m.activity == .feed || m.activity == .sip { still.head = bowlDip }
            return still
        }
        let phase = m.total
        let care = m.elapsed
        let dog = animal == "Golden dog" || animal == "Husky"
        let cat = ["Miso", "Black cat", "Orange cat"].contains(animal)
        let rhythm = animal == "Cow" ? 0.78 : animal == "Rabbit" ? 1.23 : 1.0
        let idle = 1 - m.weight(.walk)
        let sleep = m.weight(.sleep)
        let feed = m.weight(.feed), sip = m.weight(.sip), groom = m.weight(.groom)
        let nibble = (1 - cos(care * 7.5 * rhythm)) / 2
        // Three small laps and a pause let drinking read differently from chewing.
        let lap = max(0, sin(care * 8.5 * rhythm)) * min(1, max(0, 3.6 - care.truncatingRemainder(dividingBy: 1.8) * 3))
        let licking = pow(max(0, sin(care * (cat ? 4.8 : 3.4))), 2)
        var pose = Pose()
        pose.height += sin(phase * 1.8 * rhythm) * 0.008 * idle + sleep * 0.006 * sin(phase * 1.2)
        pose.height -= 0.026 * sin(m.heading) + 0.035 * m.weight(.stretch) * sin(.pi * min(1, care / m.duration))
        pose.head = feed * (bowlDip + 0.055 * nibble) + sip * (bowlDip + 0.075 * lap) + groom * licking * (cat ? 0.13 : 0.09)
        pose.head += 0.075 * m.weight(.stretch) - 0.04 * m.weight(.look) * sin(phase * 1.4)
        pose.tail = sin(phase * (dog ? 4.3 : 2.0)) * (0.045 + (dog ? 0.13 : 0.06) * m.weight(.play)) * (1 - sleep)
        pose.lift = m.jump * (animal == "Rabbit" ? 0.16 : 0.09)
        if animal == "Dragon" {
            // A flying dragon lowers to its bowl or bed. Altitude follows the
            // continuous wing phase, independently of frame rate or room width.
            pose.lift += (0.065 + 0.025 * cos(m.flightPhase * .pi / 4)) * max(0, 1 - sleep - feed - sip)
        }
        return pose
    }
    /// Distance for one complete left/right cycle in units of the rendered body
    /// width. A short stride makes paws treadmill when the illustration speeds up.
    static func stride(for animal: String) -> Double {
        switch animal {
        case "Rabbit": return 0.46
        case "Cow": return 0.22
        case "Golden dog", "Husky": return 0.28
        case "Fox": return 0.36
        default: return 0.40
        }
    }
    static func draw(animal:String,motion m:CompanionMotion,in rect:CGRect,reducedMotion:Bool=false) {
        guard let context=NSGraphicsContext.current?.cgContext,let atlas=rig(animal) else{return}
        let scale=min(rect.width*0.66/atlas.sharedBounds.width,rect.height*0.82/atlas.sharedBounds.height)
        let width=atlas.sharedBounds.width*scale,height=atlas.sharedBounds.height*scale
        let travelSpan=max(0,rect.width-width-8)
        let strideFraction = stride(for: animal)
        let cycle=m.travelDistance*travelSpan/max(1,width*strideFraction)
        let frame=atlas.frames[frameIndex(animal:animal,motion:m,reducedMotion:reducedMotion,walkCycle:cycle)]
        let left=rect.minX+4+travelSpan*m.x
        let pose = pose(animal: animal, motion: m, reducedMotion: reducedMotion)
        let floor = max(5, rect.height * 0.07)
        let lift = min(pose.lift * height, max(0, rect.height - floor - height * pose.height - 1))
        let bottom=rect.minY+floor+lift
        context.saveGState();defer{context.restoreGState()}
        context.clip(to:rect);context.interpolationQuality = .none;context.setShouldAntialias(false)
        context.translateBy(x:(left+(m.facing<0 ? width:0)).rounded(),y:bottom.rounded())
        context.scaleBy(x:m.facing<0 ? -1:1,y:1)
        context.draw(frame,in:CGRect(x:0,y:0,width:width.rounded(),height:(height * pose.height).rounded()))
    }
    static func sheet(_ animal:String)->Sheet? {
        guard let atlas=rig(animal) else{return nil}
        return Sheet(frames:atlas.frames.map{NSImage(cgImage:$0,size:atlas.sharedBounds.size)},maximum:atlas.sharedBounds.size)
    }
}
