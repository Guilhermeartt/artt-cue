/// Teclas sozinhas de zoom da timeline, como no Audition: + (ou =) aproxima, − afasta.
/// Compara o caractere, não o código da tecla, para valer em qualquer layout e no teclado numérico.
public enum ZoomKeys {
    /// Aproximar e afastar são inversos exatos: um + seguido de um − volta à mesma vista.
    public static let step = 1.25

    /// Fator de zoom da tecla, ou nil se ela não é de zoom.
    public static func factor(for characters: String?) -> Double? {
        switch characters {
        case "+", "=": return step
        case "-", "_": return 1 / step // "_" é o − com o ⇧ ainda apertado do +
        default: return nil
        }
    }
}
