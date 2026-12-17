# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeTimeline::LocalTextFormatter do
  it 'matches TextFormatter for entity-free and mixed local text' do
    rng = Random.new(112_286)
    alphabet = ['.', 'x', '<', '>', '&', '中', "\u00a0", "\n", "\r", "\r\n", ' ', "\t", '"', "'"]
    texts = Array.new(300) { Array.new(rng.rand(0..80)) { alphabet.sample(random: rng) }.join }
    texts.concat([nil, 'hello.world', 'www.example.com', 'example.com', 'https://example.com/a?b=c', '日本語https://example.com',
                  '#Mastodon ＃日本語', '@unknown ＠unknown', 'xmpp:a@example.com', 'magnet:?xt=urn:btih:x', ':emoji:'])
    # The inventory tests mention resolution separately; use empty native
    # preloaded matches rather than consulting Rails EntityCache in this spec.
    options = { preloaded_accounts: [Struct.new(:username, :domain).new('not_the_author', nil)] }
    [true, false].each do |multiline|
      opts = options.merge(multiline:)
      expect(texts.map { |text| described_class.new(text, opts).to_s }).to eq(texts.map { |text| TextFormatter.new(text, opts).to_s })
    end
  end
end
