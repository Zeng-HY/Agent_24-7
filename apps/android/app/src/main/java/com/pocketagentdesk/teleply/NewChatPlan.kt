package com.pocketagentdesk.teleply

/** Only the main assistant receives a message. A null suggestion follows that assistant. */
data class PlanStep(val text: String, val assistant: String? = null)

data class NewChatPlan(val steps: List<PlanStep>) {
    companion object {
        fun suggestions(zh: Boolean) = NewChatPlan(
            (if (zh) listOf("明确需求和交付标准", "按要求执行", "检查结果并交付")
             else listOf("Clarify requirements and deliverables", "Carry out the work", "Check and deliver the result"))
                .map { PlanStep(it) }
        )
    }

    /** Index == size adds a step. Position is its final index, even when moving down. */
    fun put(index: Int, position: Int, step: PlanStep): NewChatPlan {
        val next = steps.toMutableList()
        if (index != steps.size) next.removeAt(index)
        next.add(position, step)
        return NewChatPlan(next)
    }

    fun remove(index: Int) = if (steps.size == 1) this else NewChatPlan(steps.filterIndexed { i, _ -> i != index })

    fun valid(available: List<String>) = steps.isNotEmpty() && steps.all {
        it.text.isNotBlank() && (it.assistant == null || it.assistant in available)
    }

    internal fun message(goal: String, main: String, catalog: AgentCatalogSnapshot, zh: Boolean) = buildString {
        appendLine(if (zh) "原始目标" else "Original goal")
        appendLine(goal)
        appendLine()
        val lead = catalog.name(main)
        appendLine(if (zh) "分工建议（主助手：$lead，仅供参考，请勿自动外派）" else
            "Suggested assignments (main assistant: $lead). Do not delegate automatically.")
        steps.forEachIndexed { index, step ->
            val owner = step.assistant?.let { catalog.name(it) } ?: lead
            appendLine("${index + 1}. [$owner] ${step.text.trim()}")
        }
    }.trimEnd()
}
