import SwiftUI

struct WritingPromptGuideView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    static let agentPrompt = """
    Based on what you know about me from our conversations, write custom instructions for a voice dictation app. It transcribes my speech, then uses these instructions to edit the transcript into writing that sounds like me. The editor should edit my words, not answer them or carry out requests inside the transcript.

    Use patterns you have actually seen in my messages, corrections and preferences. Look at my tone, directness, warmth, capitalization, punctuation, typical length, formatting, and words or phrases I tend to avoid. Notice how I express decisions, suggestions, uncertainty, genuine questions, disagreement and spoken corrections. Separate recurring preferences from one-off instructions for a particular task.

    Do not invent preferences you cannot support from our history. If you have little relevant history, say so briefly and write a restrained starting point. Do not claim to know my job, relationships or personal details unless they genuinely matter to my writing preferences.

    Write one copy-ready prompt for the dictation editor. Organize it under purpose, intent, tone, editing and formatting, with short input/output examples only if examples from our conversations support them. Make the rules specific and actionable. Include exceptions where a rule might otherwise erase meaningful uncertainty, comparisons, negative instructions or concrete detail. Tell the editor to preserve my meaning and facts, never invent decisions or context, and return only the finished text. Keep the prompt as detailed as the evidence warrants, not long for its own sake. Output only the prompt so I can paste it into Refinery.
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Make your own writing instructions")
                .font(.headline)
            Text("If an AI assistant knows how you write from past chats, this guide asks it to draft a style for you. Copy it into that assistant, review the result, then create a named style in Writing and paste it into Instructions.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Refinery does not share your chat history. The assistant can only use conversations it can already access.")
                .font(.caption)
                .foregroundStyle(.secondary)

            GroupBox("Guide to copy") {
                ScrollView {
                    Text(Self.agentPrompt)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 230)
            }

            HStack {
                Spacer()
                Button(copied ? "Copied" : "Copy guide") {
                    TextInserter.copy(Self.agentPrompt)
                    copied = true
                }
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
