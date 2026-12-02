# frozen_string_literal: true

require 'digest'
require 'psych'

# Updates the family snapshot while preserving the original YAML around it.
module FamilyYamlBlock
  HEADER = '# my_bot_ruby family snapshot sha256='
  FOOTER = '# end my_bot_ruby family snapshot'

  def self.update(original, snapshot)
    stream = Psych.parse_stream(original)
    root = stream.children.first&.root
    unless stream.children.size == 1 && root.is_a?(Psych::Nodes::Mapping) && root.style == Psych::Nodes::Mapping::BLOCK
      raise ArgumentError, 'Common YAML must contain one block mapping'
    end

    keys = root.children.each_slice(2).map(&:first)
    family_keys = keys.select { |key| key.is_a?(Psych::Nodes::Scalar) && %w[family :family].include?(key.value) }
    lines = original.lines
    start = lines.each_index.select { |index| lines[index].start_with?(HEADER) }
    finish = lines.each_index.select { |index| lines[index].chomp == FOOTER }
    ending = original.include?("\r\n") ? "\r\n" : "\n"
    block = format_block(snapshot, ending)

    if start.empty? && finish.empty?
      raise ArgumentError, 'Common YAML already has a family section without a snapshot marker' unless family_keys.empty?

      insertion = lines.index { |line| line.match?(/\A\.\.\.(?:[ \t]+\#.*)?[ \t]*(?:\r?\n)?\z/) } || lines.size
      before = lines.take(insertion).join
      before += ending unless before.end_with?("\n")
      return before + block + lines.drop(insertion).join
    end

    validate_block(lines, start, finish, family_keys, keys)
    lines.take(start.first).join + block + lines.drop(finish.first + 1).join
  end

  def self.format_block(snapshot, ending)
    data = Psych.dump({ 'family' => snapshot }).delete_prefix("---\n").gsub("\n", ending)
    "#{HEADER}#{checksum(data)}#{ending}#{data}#{FOOTER}#{ending}"
  end
  private_class_method :format_block

  def self.validate_block(lines, start, finish, family_keys, keys)
    unless start.size == 1 && finish.size == 1 && start.first < finish.first
      raise ArgumentError, 'Invalid family snapshot markers in common YAML'
    end

    managed_keys = keys.select { |key| key.start_line > start.first && key.start_line < finish.first }
    original = lines[(start.first + 1)...finish.first].join
    expected = lines[start.first].chomp.delete_prefix(HEADER)
    return if family_keys.size == 1 && managed_keys == family_keys && checksum(original) == expected

    raise ArgumentError, 'Family snapshot was edited manually; keeping the repository copy'
  end
  private_class_method :validate_block

  def self.checksum(data)
    Digest::SHA256.hexdigest(data.gsub("\r\n", "\n"))
  end
  private_class_method :checksum
end
