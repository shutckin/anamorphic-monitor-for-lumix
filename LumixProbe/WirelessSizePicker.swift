import SwiftUI

// Размер картинки по Wi-Fi в окне «Без провода»: варианты, которые сообщила камера.
// Выбор запоминается, картинка перезапускается, и при запуске размер уходит камере.
struct WirelessSizePicker: View {
    @ObservedObject var sizer: LumixLiveViewSizer
    let frameSize: String
    let onChoose: (String) -> Void

    var body: some View {
        if !sizer.options.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Размер картинки")
                    .font(.subheadline.weight(.semibold))
                Text("Сейчас кадр \(frameSize)")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                ForEach(sizer.options, id: \.self) { option in
                    Button {
                        onChoose(option)
                    } label: {
                        HStack {
                            Text(verbatim: option)
                            Spacer()
                            if option == sizer.selected {
                                Image(systemName: "checkmark")
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .accessibilityAddTraits(option == sizer.selected ? .isSelected : [])
                }
            }
        }
    }
}
