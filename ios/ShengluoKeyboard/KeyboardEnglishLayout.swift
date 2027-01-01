import SwiftUI

extension KeyboardRootView {
    var englishKeyboard: some View {
        let lettersRow1 = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
        let lettersRow2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
        let lettersRow3 = ["z", "x", "c", "v", "b", "n", "m"]
        let numbersRow1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
        let numbersRow2 = ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""]
        let numbersRow3 = [".", ",", "?", "!", "'"]
        let symbolsRow1 = ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]
        let symbolsRow2 = ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"]
        let symbolsRow3 = [".", ",", "?", "!", "'"]
        let keyHeight: CGFloat = model.needsInputModeSwitchKey ? 44 : 36
        let isLetters = englishInputMode == .letters
        let isSymbols = englishInputMode == .symbols
        let row1 = switch englishInputMode {
        case .letters: lettersRow1
        case .numbers: numbersRow1
        case .symbols: symbolsRow1
        }
        let row2 = switch englishInputMode {
        case .letters: lettersRow2
        case .numbers: numbersRow2
        case .symbols: symbolsRow2
        }
        let row3 = switch englishInputMode {
        case .letters: lettersRow3
        case .numbers: numbersRow3
        case .symbols: symbolsRow3
        }
        let shiftIcon = isShifted ? "shift.fill" : "shift"
        let shiftLabel = isShifted ? "大写" : "切换大小写"

        return VStack(spacing: 6) {
            keyRow(row1, height: keyHeight)
            keyRow(row2, height: keyHeight)
                .padding(.horizontal, isLetters ? 14 : 0)

            HStack(spacing: 5) {
                if isLetters {
                    Button(action: handleShiftTap) {
                        Image(systemName: isCapsLocked ? "capslock.fill" : shiftIcon)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle((isShifted || isCapsLocked) ? accent : .primary)
                            .frame(width: 40, height: keyHeight)
                            .background((isShifted || isCapsLocked) ? activeSegmentSurface : secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                            }
                    }
                    .buttonStyle(KeyboardPressStyle())
                    .accessibilityLabel(isCapsLocked ? "大写锁定已开启" : shiftLabel)
                } else {
                    Button {
                        englishInputMode = isSymbols ? .numbers : .symbols
                    } label: {
                        Text(isSymbols ? "123" : "#+=")
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(accent)
                            .frame(width: 42, height: keyHeight)
                            .background(secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                            }
                    }
                    .buttonStyle(KeyboardPressStyle())
                    .accessibilityLabel(isSymbols ? "切换数字" : "切换更多符号")
                }

                keyRow(row3, height: keyHeight)

                Button(action: onBackspace) {
                    Image(systemName: "delete.left")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(accent)
                        .frame(width: 40, height: keyHeight)
                        .background(secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel("删除")
            }

            HStack(spacing: 6) {
                Button {
                    englishInputMode = isLetters ? .numbers : .letters
                } label: {
                    Text(isLetters ? "123" : "ABC")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(width: 48, height: keyHeight)
                        .background(secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel(isLetters ? "切换数字与符号" : "切换字母")

                if model.needsInputModeSwitchKey {
                    Button(action: onNextKeyboard) {
                        Image(systemName: "globe")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 40, height: keyHeight)
                            .background(secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                            }
                    }
                    .buttonStyle(KeyboardPressStyle())
                    .accessibilityLabel("切换键盘")
                }

                Button(action: onSpace) {
                    Text("space")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: keyHeight)
                        .background(primarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel("空格")

                Button(action: onReturn) {
                    Text("换行")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(micForeground)
                        .frame(width: 66, height: keyHeight)
                        .background(micFill, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel("换行")
            }
        }
    }

    private func keyRow(_ keys: [String], height: CGFloat) -> some View {
        HStack(spacing: 5) {
            ForEach(keys, id: \.self) { rawKey in
                let isLetters = englishInputMode == .letters
                let label = (isLetters && (isShifted || isCapsLocked)) ? rawKey.uppercased() : rawKey
                Button {
                    onInsertText(label)
                    if isLetters && isShifted && !isCapsLocked {
                        isShifted = false
                    }
                } label: {
                    Text(label)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .background(primarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle(highlight: accent))
                .accessibilityLabel(label)
            }
        }
    }

    private func handleShiftTap() {
        let now = Date()
        if now.timeIntervalSince(lastShiftTap) < 0.35 {
            isCapsLocked.toggle()
            isShifted = isCapsLocked
        } else if isCapsLocked {
            isCapsLocked = false
            isShifted = false
        } else {
            isShifted.toggle()
        }
        lastShiftTap = now
    }
}
