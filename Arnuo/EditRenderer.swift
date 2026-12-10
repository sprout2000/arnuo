import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

// MARK: - 描画（Core Image）

/// 編集の内容を画像に反映する。表示用の小さな画像にも、保存用の元の大きさの画像にも同じ処理を使う
enum EditRenderer {
    /// Core Image の描画に使う（GPU を使う。CIContext は複数のスレッドから使っても安全な型）
    static let context = CIContext(options: [.cacheIntermediates: false])

    /// 編集した画像を作る
    /// - Parameter applyCrop: 切り抜くか（「トリミングと回転」のタブでは、切り抜く前の画像に枠を重ねて表示する）
    /// - Parameters:
    ///   - mask: 写っている人や物の範囲（白）。背景をぼかす・消す・置き換えるときに使う
    ///   - drawsMarkup: マークアップの線を描き込むか（編集画面では、線は画面の側で重ねて描く）
    ///   - enhancement: 自動補正の分析結果。nil なら、自動補正がオンのときにここで分析する
    static func render(_ source: CGImage, _ settings: EditSettings, applyCrop: Bool = true,
                       mask: CGImage? = nil, drawsMarkup: Bool = true,
                       enhancement: AutoEnhancement? = nil) -> CGImage? {
        var image = backgroundApplied(CIImage(cgImage: source), settings, mask: mask)
        image = geometry(image, settings)
        image = autoEnhanced(image, settings, enhancement: enhancement)
        let geometrySize = image.extent.size
        if applyCrop { image = cropped(image, to: settings.crop) }
        image = colorAdjusted(image, settings)
        image = sharpened(image, settings, longestSide: max(geometrySize.width, geometrySize.height))
        image = filtered(image, settings)
        image = vignetted(image, settings)
        guard let rendered = context.createCGImage(image, from: image.extent, format: .RGBA8,
                                                   colorSpace: source.drawingColorSpace)
        else { return nil }
        guard drawsMarkup, !settings.strokes.isEmpty else { return rendered }
        return drawStrokes(settings.strokes, on: rendered,
                           crop: applyCrop ? settings.crop : CGRect(x: 0, y: 0, width: 1, height: 1),
                           geometrySize: geometrySize)
    }

    /// 背景をぼかす・消す・置き換える（写っている人や物の範囲は、そのまま残す）
    static func backgroundApplied(_ input: CIImage, _ settings: EditSettings, mask: CGImage?) -> CIImage {
        guard settings.background != .none, let mask else { return input }
        var maskImage = CIImage(cgImage: mask)
        // 範囲の画像の大きさが違えば、画像に合わせる
        let sx = input.extent.width / maskImage.extent.width
        let sy = input.extent.height / maskImage.extent.height
        if sx != 1 || sy != 1 {
            maskImage = maskImage.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }
        let backgroundImage: CIImage
        switch settings.background {
        case .none:
            return input
        case .blur:
            // ぼかしの強さは、画像の長い辺に対する割合で決める（表示用の小さな画像でも、保存用でも同じ見た目）
            let longest = max(input.extent.width, input.extent.height)
            let sigma = Double(longest) * 0.02 * settings.backgroundBlur / 100
            guard sigma > 0.1 else { return input }
            backgroundImage = input.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent)
        case .remove:
            backgroundImage = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: input.extent)
        case .color:
            let c = settings.backgroundColor
            backgroundImage = CIImage(color: CIColor(red: CGFloat(c.red), green: CGFloat(c.green), blue: CGFloat(c.blue)))
                .cropped(to: input.extent)
        }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = input
        blend.backgroundImage = backgroundImage
        blend.maskImage = maskImage
        return blend.outputImage?.cropped(to: input.extent) ?? input
    }

    /// マークアップの線を描き込む
    /// - Parameters:
    ///   - crop: 画像が切り抜かれている範囲（割合）
    ///   - geometrySize: 切り抜く前の画像の大きさ（線の太さを決めるのに使う）
    static func drawStrokes(_ strokes: [MarkupStroke], on image: CGImage, crop: CGRect, geometrySize: CGSize) -> CGImage? {
        let width = image.width
        let height = image.height
        guard crop.width > 0, crop.height > 0,
              let context = image.makeBitmapContext(width: width, height: height) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let longest = max(geometrySize.width, geometrySize.height)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for stroke in strokes where !stroke.points.isEmpty {
            let points = stroke.points.map { p in
                // 切り抜いた画像の中の位置（CGContext は左下が原点）
                CGPoint(x: (p.x - crop.minX) / crop.width * CGFloat(width),
                        y: CGFloat(height) - (p.y - crop.minY) / crop.height * CGFloat(height))
            }
            let c = stroke.color
            context.saveGState()
            context.setBlendMode(stroke.tool == .highlighter ? .multiply : .normal)
            context.setStrokeColor(red: CGFloat(c.red), green: CGFloat(c.green), blue: CGFloat(c.blue), alpha: CGFloat(stroke.opacity))
            context.setLineWidth(max(1, CGFloat(stroke.width) * longest))
            context.beginPath()
            context.move(to: points[0])
            // 1 点だけのときも、丸い点として描く
            for point in points.dropFirst() { context.addLine(to: point) }
            if points.count == 1 { context.addLine(to: points[0]) }
            context.strokePath()
            context.restoreGState()
        }
        return context.makeImage() ?? image
    }

    /// 割合で表した位置を、画像と一緒に右へ 90° ずつ回す（負の数なら左へ）
    static func rotatedPoint(_ point: CGPoint, clockwiseTurns: Int) -> CGPoint {
        var p = point
        for _ in 0..<(((clockwiseTurns % 4) + 4) % 4) {
            p = CGPoint(x: 1 - p.y, y: p.x)
        }
        return p
    }

    /// 回転・反転・傾きの補正をした画像（切り抜く前）。左下が原点になるようにそろえる
    static func geometry(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        let orientations: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        var image = normalized(input.oriented(orientations[((settings.quarterTurns % 4) + 4) % 4]))
        if settings.flipHorizontal { image = normalized(image.oriented(.upMirrored)) }
        if settings.flipVertical { image = normalized(image.oriented(.downMirrored)) }
        if settings.straighten != 0 {
            // 回したうえで、四隅に余白が出ないよう拡大し、元と同じ大きさに切り抜く
            let w = image.extent.width
            let h = image.extent.height
            let angle = CGFloat(settings.straighten) * .pi / 180
            let c = abs(cos(angle))
            let s = abs(sin(angle))
            let scale = max((w * c + h * s) / w, (w * s + h * c) / h)
            // Core Image は左下が原点で、正の角度は反時計回り。時計回りにするので角度の符号を反転する
            let transform = CGAffineTransform(translationX: w / 2, y: h / 2)
                .rotated(by: -angle)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -w / 2, y: -h / 2)
            image = image.clampedToExtent().transformed(by: transform)
                .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return image
    }

    /// 切り抜く（範囲は左上が原点の割合）
    static func cropped(_ image: CIImage, to crop: CGRect) -> CIImage {
        let w = image.extent.width
        let h = image.extent.height
        let rect = CGRect(x: image.extent.minX + crop.minX * w,
                          y: image.extent.minY + (1 - crop.maxY) * h,
                          width: crop.width * w, height: crop.height * h)
            .integral.intersection(image.extent)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return image }
        return normalized(image.cropped(to: rect))
    }

    /// 自動補正。画像を調べて、明るさ・色合い・鮮やかさなどを整えるフィルターを Core Image に選んでもらう
    /// （切り抜く前の画像全体で調べるので、どのタブでも同じ結果になる）
    static func autoEnhanced(_ input: CIImage, _ settings: EditSettings,
                             enhancement: AutoEnhancement? = nil) -> CIImage {
        guard settings.autoEnhance else { return input }
        return (enhancement ?? AutoEnhancement.analyze(input)).apply(to: input)
    }

    /// 自動補正の分析をする（背景の処理と回転・反転・傾きの補正をしたあとの画像で）。
    /// 結果は、settings.autoEnhanceAnalysisKey と、背景の範囲（mask）が変わらない限り使い回せる
    static func analyzeAutoEnhancement(_ source: CGImage, _ settings: EditSettings,
                                       mask: CGImage?) -> AutoEnhancement {
        let image = geometry(backgroundApplied(CIImage(cgImage: source), settings, mask: mask), settings)
        return AutoEnhancement.analyze(image)
    }

    /// 明るさと色の調整
    static func colorAdjusted(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        var image = input
        if settings.exposure != 0 {
            let filter = CIFilter.exposureAdjust()
            filter.inputImage = image
            filter.ev = Float(settings.exposure / 50)              // ±2 EV
            image = filter.outputImage ?? image
        }
        if settings.highlights < 0 || settings.shadows != 0 {
            let filter = CIFilter.highlightShadowAdjust()
            filter.inputImage = image
            filter.highlightAmount = Float(1 + min(0, settings.highlights) / 100)   // 暗くする: 1 → 0
            filter.shadowAmount = Float(settings.shadows / 100)                     // -1〜1
            image = filter.outputImage ?? image
        }
        if settings.highlights > 0 {
            // 明るい部分を持ち上げる
            let t = CGFloat(settings.highlights / 100)
            let filter = CIFilter.toneCurve()
            filter.inputImage = image
            filter.point0 = CGPoint(x: 0, y: 0)
            filter.point1 = CGPoint(x: 0.25, y: 0.25)
            filter.point2 = CGPoint(x: 0.5, y: 0.5 + 0.04 * t)
            filter.point3 = CGPoint(x: 0.75, y: 0.75 + 0.12 * t)
            filter.point4 = CGPoint(x: 1, y: 1)
            image = filter.outputImage ?? image
        }
        if settings.brightness != 0 || settings.contrast != 0 || settings.saturation != 0 {
            let filter = CIFilter.colorControls()
            filter.inputImage = image
            filter.brightness = Float(settings.brightness / 400)      // ±0.25
            filter.contrast = Float(1 + settings.contrast / 200)      // 0.5〜1.5
            filter.saturation = Float(1 + settings.saturation / 100)  // 0〜2
            image = filter.outputImage ?? image
        }
        if settings.warmth != 0 || settings.tint != 0 {
            // 写真の白がもっと高い色温度の光で写ったものとみなすと、暖かい（黄色い）色になる
            let filter = CIFilter.temperatureAndTint()
            filter.inputImage = image
            filter.neutral = CIVector(x: 6500 + CGFloat(settings.warmth) * 30, y: CGFloat(settings.tint))
            filter.targetNeutral = CIVector(x: 6500, y: 0)
            image = filter.outputImage ?? image
        }
        return image.cropped(to: input.extent)
    }

    /// シャープネス。正は輪郭をくっきりさせ、負はやわらかく（ぼかす）。
    /// 効き具合は画像の長い辺に対する割合で決める（表示用の小さな画像でも、保存用でも同じ見た目）
    /// - Parameter longestSide: 切り抜く前の画像の長い辺（切り抜いても効き具合が変わらないように）
    static func sharpened(_ input: CIImage, _ settings: EditSettings, longestSide: CGFloat) -> CIImage {
        guard settings.sharpness != 0 else { return input }
        let amount = settings.sharpness / 100
        if amount > 0 {
            let filter = CIFilter.unsharpMask()
            filter.inputImage = input
            filter.radius = Float(longestSide * 0.0015)   // 2048 ピクセルで約 3 ピクセル
            filter.intensity = Float(amount * 1.5)
            return filter.outputImage?.cropped(to: input.extent) ?? input
        }
        let sigma = Double(longestSide) * 0.002 * -amount    // 2048 ピクセルで最大約 4 ピクセル
        guard sigma > 0.1 else { return input }
        return input.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent)
    }

    /// フィルター。強さが 1 未満なら、元の画像と混ぜる
    static func filtered(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        guard let name = settings.filter.filterName, settings.filterIntensity > 0,
              let filter = CIFilter(name: name) else { return input }
        filter.setValue(input, forKey: kCIInputImageKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return input }
        guard settings.filterIntensity < 1 else { return output }
        let mix = CIFilter.dissolveTransition()
        mix.inputImage = input
        mix.targetImage = output
        mix.time = Float(settings.filterIntensity)
        return mix.outputImage?.cropped(to: input.extent) ?? output
    }

    /// 周辺減光（四隅を暗くする）
    static func vignetted(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        guard settings.vignette > 0 else { return input }
        let filter = CIFilter.vignette()
        filter.inputImage = input
        filter.intensity = Float(settings.vignette / 100 * 1.5)
        filter.radius = 1.5
        return filter.outputImage?.cropped(to: input.extent) ?? input
    }

    /// 左下が (0, 0) になるように動かす
    static func normalized(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    /// 元の大きさの画像に編集を反映して保存する（元のファイルは変えない）
    static func export(from url: URL, settings: EditSettings, to destination: URL, format: ExportFormat) -> Bool {
        guard let decoded = CanvasView.decodeImage(at: url),
              let source = decoded.processingImage else { return false }
        // 背景を変えるときは、元の大きさの画像で、写っている人や物の範囲を求め直す
        let mask = settings.background == .none ? nil : SubjectMask.make(for: source)
        // 自動補正は、元の大きさの画像で 1 回だけ分析する（フィルターの値には、ピクセル数で決まるものもあるため）
        guard let edited = render(source, settings, mask: mask) else { return false }
        return ViewerModel.writeImage(edited, metadataFrom: url, to: destination, format: format)
    }

    /// 切り抜く範囲のいちばん小さい幅・高さ（画像の大きさに対する割合）
    static let minimumCropSize: CGFloat = 0.05

    /// 枠のつまみを動かしたあとの、切り抜く範囲（反対側の辺や角は動かさない）
    /// - Parameters:
    ///   - start: ドラッグを始めたときの範囲（割合）
    ///   - left, right, top, bottom: つまみが動かす辺
    ///   - dx, dy: ドラッグした量（画像の大きさに対する割合）
    ///   - ratio: 縦横の比（ピクセルでの「幅 ÷ 高さ」）。自由なら nil
    ///   - imageAspect: 画像の「幅 ÷ 高さ」
    ///   - minimum: いちばん小さい幅・高さ（割合）
    static func resizedCrop(_ start: CGRect, left: Bool, right: Bool, top: Bool, bottom: Bool,
                            dx: CGFloat, dy: CGFloat, ratio: CGFloat?, imageAspect: CGFloat,
                            minimum: CGFloat) -> CGRect {
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        if left { minX = min(max(start.minX + dx, 0), maxX - minimum) }
        if right { maxX = max(min(start.maxX + dx, 1), minX + minimum) }
        if top { minY = min(max(start.minY + dy, 0), maxY - minimum) }
        if bottom { maxY = max(min(start.maxY + dy, 1), minY + minimum) }

        guard let ratio, imageAspect > 0 else {
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
        // 縦横の比を保つ（割合で表した「幅 ÷ 高さ」）。幅に合わせて高さを決め、はみ出すなら縮める
        let normalizedRatio = ratio / imageAspect
        var width = maxX - minX
        var height = width / normalizedRatio
        let anchorX = left ? start.maxX : start.minX
        let anchorY = top ? start.maxY : start.minY
        let maxWidth = left ? anchorX : 1 - anchorX
        let maxHeight = top ? anchorY : 1 - anchorY
        if height > maxHeight {
            height = maxHeight
            width = height * normalizedRatio
        }
        if width > maxWidth {
            width = maxWidth
            height = width / normalizedRatio
        }
        let x = left ? anchorX - width : anchorX
        let y = top ? anchorY - height : anchorY
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// 縦横の比を決めたときの、切り抜く範囲。いまの範囲の中心を保ち、画像に収まるいちばん大きな範囲にする
    /// - Parameters:
    ///   - ratio: 切り抜く範囲の「幅 ÷ 高さ」（ピクセルで）
    ///   - imageAspect: 画像の「幅 ÷ 高さ」
    static func cropRect(ratio: CGFloat, imageAspect: CGFloat, around current: CGRect) -> CGRect {
        // 割合で表したときの「幅 ÷ 高さ」
        let normalizedRatio = ratio / imageAspect
        var width: CGFloat = 1
        var height = width / normalizedRatio
        if height > 1 {
            height = 1
            width = normalizedRatio
        }
        var x = current.midX - width / 2
        var y = current.midY - height / 2
        x = min(max(x, 0), 1 - width)
        y = min(max(y, 0), 1 - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// 写っている人や物の範囲を見つける（macOS の Vision を使う。処理は Mac の中で行う）
enum SubjectMask {
    /// 写っている人や物の範囲を白、背景を黒にした、画像と同じ大きさのグレーの画像。見つからなければ nil
    static func make(for image: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first, !observation.allInstances.isEmpty,
              let buffer = try? observation.generateScaledMaskForImage(forInstances: observation.allInstances,
                                                                       from: handler) else { return nil }
        let mask = CIImage(cvPixelBuffer: buffer)
        return EditRenderer.context.createCGImage(mask, from: mask.extent, format: .L8,
                                                  colorSpace: CGColorSpaceCreateDeviceGray())
    }
}

/// 画像をスレッドをまたいで渡すための入れ物（作ったあとは変えない）
struct SendableImage: @unchecked Sendable {
    let cgImage: CGImage
}

// MARK: - 自動補正の分析結果

/// 自動補正で、どのフィルターをどの値でかけるか。
/// 写真の分析（明るさの分布や顔の色など）は重いので、1 回だけ行い、スライダーを動かすたびには繰り返さない。
/// 中の値（数値・ベクトル・色）は作ったあとで変えないので、スレッドをまたいで渡してよい（@unchecked Sendable）
struct AutoEnhancement: @unchecked Sendable {
    /// かけるフィルターの名前と、入力の画像以外の値
    private let steps: [(name: String, parameters: [String: Any])]

    /// フィルターの名前（かける順）
    var filterNames: [String] { steps.map(\.name) }

    /// 画像を分析して、自動補正の内容を決める（赤目の補正はしない）
    static func analyze(_ image: CIImage) -> AutoEnhancement {
        let filters = image.autoAdjustmentFilters(options: [.redEye: false])
        return AutoEnhancement(steps: filters.map { filter in
            var parameters: [String: Any] = [:]
            for key in filter.inputKeys where key != kCIInputImageKey {
                if let value = filter.value(forKey: key) { parameters[key] = value }
            }
            return (filter.name, parameters)
        })
    }

    /// 分析した内容で補正する
    func apply(to input: CIImage) -> CIImage {
        var image = input
        for step in steps {
            guard let filter = CIFilter(name: step.name) else { continue }
            for (key, value) in step.parameters { filter.setValue(value, forKey: key) }
            filter.setValue(image, forKey: kCIInputImageKey)
            image = filter.outputImage ?? image
        }
        return image.cropped(to: input.extent)
    }
}
