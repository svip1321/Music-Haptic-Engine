import Foundation
let data=FileHandle.standardInput.readDataToEndOfFile()
let keys=try JSONDecoder().decode([String].self,from:data)
let result=keys.map { value in
    (value.applyingTransform(StringTransform("Simplified-Traditional"),reverse:false) ?? value)
        .replacingOccurrences(of:"觸感引擎 → 音樂",with:"触感引擎 → 音乐")
        .replacingOccurrences(of:"觸感引擎 → model",with:"触感引擎 → model")
}
FileHandle.standardOutput.write(try JSONEncoder().encode(result))
