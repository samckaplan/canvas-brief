import Foundation

/// Synthetic sample data for screenshots and first-run exploration
/// (launch with `-demo`). None of it is real.
enum DemoData {
    static func load(into store: Store) {
        let cal = Calendar.current
        func day(_ offset: Int, _ hour: Int? = nil, _ minute: Int = 0) -> String {
            let d = cal.date(byAdding: .day, value: offset, to: .now)!
            guard let hour else { return Due.string(d, hasTime: false) }
            return Due.string(cal.date(bySettingHour: hour, minute: minute, second: 0, of: d)!, hasTime: true)
        }

        try? store.replaceReferences(source: "canvas", refs: [
            Reference(id: "canvas:assignment:4471", source: "canvas", kind: "assignment", title: "Lab Report 6: Enzyme Kinetics",
                      course: "BIO 201", due: day(0, 23, 59), url: nil, points: 20, submitted: false),
            Reference(id: "canvas:assignment:4502", source: "canvas", kind: "assignment", title: "Problem Set 7: Recursion",
                      course: "CS 161", due: day(1, 9), url: nil, points: 10, submitted: false),
            Reference(id: "canvas:quiz:918", source: "canvas", kind: "quiz", title: "Quiz 5: Elasticity",
                      course: "ECON 102", due: day(3, 14), url: nil, points: 5, submitted: false),
        ])

        let transcript = """
        Okay so tonight I really need to finish the enzyme kinetics lab report, that's due at midnight. \
        I should email Professor Alvarez about an extension on the econ thing just in case. \
        Pick up my prescription from the pharmacy, that's done actually, I did that this afternoon. \
        Tomorrow morning the recursion problem set is due, I've done like two of five. \
        Read chapter twelve before section in two days. Call mom back about Christmas flights. \
        And I keep forgetting to return the library books, they're due in three days. Gym every weekday at 7, starting tomorrow.
        """
        _ = try? store.addMessage(role: .user, text: transcript, sentPayload: nil, model: nil, changeSetId: nil)

        let ops = """
        {"reply":"Added 8 tasks, linked 2 to Canvas and set the gym to repeat on weekdays.","ops":[
        {"op":"add","title":"Finish enzyme kinetics lab report","due":"\(day(0, 23, 59))","priority":3,"list":"BIO 201","ref":"canvas:assignment:4471"},
        {"op":"add","title":"Email Professor Alvarez about extension","due":"\(day(0, 17))","priority":2,"list":"ECON 102"},
        {"op":"add","title":"Pick up prescription","list":"Health"},
        {"op":"add","title":"Finish recursion problem set","due":"\(day(1, 9))","priority":2,"list":"CS 161","ref":"canvas:assignment:4502","notes":"2 of 5 done"},
        {"op":"add","title":"Read chapter 12 before section","due":"\(day(2, 14))","list":"ECON 102"},
        {"op":"add","title":"Call Mom about Christmas flights","list":"People"},
        {"op":"add","title":"Return library books","due":"\(day(3))","list":"Errands"},
        {"op":"add","title":"Go to the gym","due":"\(day(1, 7))","list":"Health","repeat":"weekdays"}
        ]}
        """
        guard let first = try? store.applyOps(opsJson: ops) else { return }
        _ = try? store.addMessage(role: .assistant, text: first.reply, sentPayload: "Sample data: nothing was sent.", model: "Sample", changeSetId: first.changeSet.id)

        let followUp = "Oh and the prescription, I already picked that up. Lab report, finish the enzyme lab tonight, need the graphs."
        _ = try? store.addMessage(role: .user, text: followUp, sentPayload: nil, model: nil, changeSetId: nil)
        let tasks = store.tasks()
        let rx = tasks.first { $0.title.contains("prescription") }?.id ?? ""
        let second = try? store.applyOps(opsJson: """
        {"reply":"Marked the prescription done and added a note to your lab report.","ops":[
        {"op":"complete","id":"\(rx)"},
        {"op":"add","title":"Finish the enzyme lab","notes":"Needs the graphs"}
        ]}
        """)
        if let second {
            _ = try? store.addMessage(role: .assistant, text: second.reply, sentPayload: "Sample data: nothing was sent.", model: "Sample", changeSetId: second.changeSet.id)
        }
    }
}
