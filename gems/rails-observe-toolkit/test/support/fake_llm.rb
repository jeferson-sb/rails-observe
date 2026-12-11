# A scripted stand-in for a model provider, with the two methods of the Llm interface. `calls` are the tool calls it
# makes while exploring, as [name, arguments] pairs; `answer` is what it concludes (a Hash, a String, or a callable that
# receives the prompt it was given).
class FakeLlm
  Investigation = RailsObserve::Toolkit::Investigation

  attr_reader :explorations, :conclusions, :tool_results

  def initialize(calls: [], answer: nil, explore_usage: [ 100, 20 ], conclude_usage: [ 300, 80 ], failure: nil)
    @calls = calls
    @answer = answer
    @explore_usage = Investigation::Usage.new(input_tokens: explore_usage[0], output_tokens: explore_usage[1])
    @conclude_usage = Investigation::Usage.new(input_tokens: conclude_usage[0], output_tokens: conclude_usage[1])
    @failure = failure
    @explorations = []
    @conclusions = []
    @tool_results = []
  end

  def explore(system:, task:, tools:, max_rounds:, max_tool_calls:)
    @explorations << { system: system, task: task, tool_names: tools.map(&:name), max_rounds: max_rounds, max_tool_calls: max_tool_calls }
    @calls.each do |name, arguments|
      tool = tools.find { |candidate| candidate.name == name } or raise "no tool #{name}"
      @tool_results << tool.call.call(arguments || {})
    end
    Investigation::Exploration.new(text: "looked", usage: @explore_usage)
  end

  def conclude(system:, prompt:, schema:)
    @conclusions << { system: system, prompt: prompt, schema: schema }
    raise @failure if @failure

    text = @answer.respond_to?(:call) ? @answer.call(prompt) : (@answer.is_a?(String) ? @answer : JSON.generate(@answer))
    Investigation::Conclusion.new(text: text, usage: @conclude_usage)
  end
end
