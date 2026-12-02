# frozen_string_literal: true

require_relative '../lib/services/family_yaml_block'

RSpec.describe FamilyYamlBlock do
  let(:legacy) { "---\n# Комментарий к существующим данным\n:words:\n  - hello\n...\n" }
  let(:snapshot) { { 'version' => 5, 'records' => [{ 'body' => 'Покупки' }], 'sources' => [] } }

  it 'keeps the existing YAML bytes, including comments and the document end' do
    updated = described_class.update(legacy, snapshot)
    expect(updated).to start_with(legacy.delete_suffix("...\n"))
    expect(updated).to end_with("...\n")
    data = Psych.safe_load(updated, permitted_classes: [Symbol])
    expect(data).to eq({ words: ['hello'], 'family' => snapshot })
    expect(described_class.update(updated, snapshot)).to eq(updated)
  end

  it 'replaces a previously generated block after unrelated lines change' do
    original = described_class.update(legacy, snapshot).sub('- hello', '- hi')
    replacement = snapshot.merge('records' => [])
    updated = described_class.update(original, replacement)

    expect(updated).to include("# Комментарий к существующим данным\n:words:\n  - hi\n")
    expect(Psych.safe_load(updated, permitted_classes: [Symbol])['family']).to eq(replacement)
  end

  it 'preserves manually edited family data by refusing to replace the block' do
    edited = described_class.update(legacy, snapshot).sub('Покупки', 'Поездка')

    expect { described_class.update(edited, snapshot) }.to raise_error(ArgumentError, /edited manually/)
  end

  it 'accepts a worktree with CRLF line endings' do
    original = described_class.update(legacy, snapshot).gsub("\n", "\r\n")

    expect(described_class.update(original, snapshot)).to eq(original)
  end
end
