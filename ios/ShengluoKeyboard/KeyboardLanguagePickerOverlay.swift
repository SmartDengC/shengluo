import SwiftUI

extension KeyboardRootView {
    var languagePickerOverlay: some View {
        VStack(spacing: 0) {
            pickerStatusHeader
                .padding(.top, 10)

            HStack(spacing: pickerLanguages.count >= 4 ? 8 : 12) {
                ForEach(pickerLanguages) { language in
                    languageCard(for: language)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            Spacer(minLength: 16)

            pickerCancelPill
                .padding(.bottom, 16)
        }
        .frame(maxWidth: 560, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    private func pickerLanguageCode(for language: TranslationLanguage) -> String {
        switch language {
        case .english: "EN"
        case .chinese: "ZH"
        case .japanese: "JA"
        case .korean: "KO"
        case .french: "FR"
        case .german: "DE"
        case .spanish: "ES"
        }
    }

    private var pickerStatusHeader: some View {
        Group {
            if let language = hoveredLanguage {
                HStack(spacing: 5) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("松开翻译为 \(language.title)")
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(accentSurface, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(accent.opacity(isDark ? 0.28 : 0.18), lineWidth: 0.75)
                }
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                    Text("上滑选择翻译语言")
                        .font(.footnote.weight(.medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }
        }
        .frame(minHeight: 28)
    }

    private func languageCard(for language: TranslationLanguage) -> some View {
        let isSelected = hoveredLanguage == language
        let hasOtherSelection = hoveredLanguage != nil && !isSelected
        let isCurrentDefault = model.selectedLanguage == language
        let cardGradient: LinearGradient = if isSelected {
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.12, green: 0.46, blue: 0.41), Color(red: 0.07, green: 0.34, blue: 0.31)]
                    : [Color(red: 0.09, green: 0.39, blue: 0.35), Color(red: 0.05, green: 0.29, blue: 0.27)],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            LinearGradient(
                colors: [
                    isDark ? Color(red: 0.18, green: 0.24, blue: 0.25) : Color.white.opacity(0.94),
                    isDark ? Color(red: 0.16, green: 0.22, blue: 0.23) : Color.white.opacity(0.90)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }

        let codeColor = isCurrentDefault ? accent : Color.secondary
        let selectedBorder = isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.06)
        let defaultBorderOpacity = isDark ? 0.35 : 0.24
        let defaultBorder = isCurrentDefault ? accent.opacity(defaultBorderOpacity) : hairline
        let selectedScale = reduceMotion ? 1.0 : 1.06
        let defaultScale = hasOtherSelection ? 0.96 : 1.0

        return VStack(spacing: 3) {
            Text(language.title)
                .font(pickerLanguages.count >= 4 ? .subheadline.weight(.semibold) : .body.weight(.semibold))
                .foregroundStyle(isSelected ? .white : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            HStack(spacing: 4) {
                if isCurrentDefault && !isSelected {
                    Circle()
                        .fill(accent)
                        .frame(width: 4.5, height: 4.5)
                }
                Text(pickerLanguageCode(for: language))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.82) : codeColor)
            }
        }
        .frame(maxWidth: pickerLanguages.count <= 2 ? 156 : .infinity)
        .frame(height: 64)
        .padding(.horizontal, pickerLanguages.count >= 4 ? 6 : 12)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: LanguagePillFrameKey.self,
                    value: [language: proxy.frame(in: .named("keyboardSurface"))]
                )
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(cardGradient)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isSelected ? selectedBorder : defaultBorder, lineWidth: 0.75)
        }
        .shadow(
            color: isSelected
                ? micFill.opacity(isDark ? 0.42 : 0.30)
                : Color.black.opacity(isDark ? 0.20 : 0.06),
            radius: isSelected ? 14 : 6,
            y: isSelected ? 6 : 2
        )
        .scaleEffect(isSelected ? selectedScale : defaultScale)
        .offset(y: isSelected && !reduceMotion ? -5 : 0)
        .opacity(hasOtherSelection ? 0.72 : 1.0)
    }

    private var pickerCancelPill: some View {
        let isCancelActive = hoveredLanguage == nil
        let labelColor: Color = isCancelActive ? .primary.opacity(0.78) : .secondary.opacity(0.75)
        let fillColor: Color = if isCancelActive {
            isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.06)
        } else {
            isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.03)
        }
        let strokeColor: Color = if isCancelActive {
            isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.07)
        } else {
            .clear
        }

        return HStack(spacing: 6) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
            Text(isCancelActive ? "松开取消" : "滑回此处取消")
                .font(.footnote.weight(.medium))
        }
        .foregroundStyle(labelColor)
        .padding(.horizontal, 18)
        .frame(height: 40)
        .background(fillColor, in: Capsule())
        .overlay {
            Capsule().strokeBorder(strokeColor, lineWidth: 0.75)
        }
        .scaleEffect(isCancelActive ? 1.0 : 0.94)
        .opacity(isCancelActive ? 1.0 : 0.65)
    }
}
