// swiftc Sources/TouchJockey/OutputTimingScale.swift scripts/timing_scale_test.swift -o build/obj/timing_scale_test
@main
enum TimingScaleTest {
    static func main() {
        let full = OutputTimingScale(limit: 3000, center: nil)
        for ms in -3000...3000 {
            precondition(full.milliseconds(full.position(ms)) == ms)
            let fine = OutputTimingScale(limit: 3000, center: ms)
            precondition(fine.milliseconds(0) == max(-3000, ms - 50))
            precondition(fine.milliseconds(1) == min(3000, ms + 50))
            for offset in -50...50 {
                let value = min(3000, max(-3000, ms + offset))
                precondition(fine.milliseconds(fine.position(value)) == value)
            }
        }
        precondition(full.nudged(2999, by: 10) == 3000)
        precondition(full.nudged(-2999, by: -10) == -3000)
        precondition(full.nudged(-1, by: 1) == 0)
        precondition(full.nudged(0, by: -1) == -1)
        print("Output timing scale and steps passed")
    }
}
