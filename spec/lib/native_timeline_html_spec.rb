# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeTimeline::Html do
  subject(:formatter) { described_class.new }

  it 'matches the stock remote formatter over successive fragments' do
    fragments = [nil, '', " \t\n", '<p>Hello &amp; world 🌏</p>',
                 '<span class="u-url hidden" translate="yes">hi</span>',
                 '<h2>heading</h2><a href="javascript:alert(1)">unsafe</a>',
                 "<p>one\r\ntwo\u0001\uFDD0</p>", '<math><semantics><annotation encoding="application/x-tex">a &lt; b</annotation></semantics></math>']

    expect(fragments.map { |text| formatter.strict(text) }).to eq(fragments.map { |text| HtmlAwareFormatter.new(text, false).to_s })
  end

  it 'keeps the oEmbed and remote text configurations separate' do
    fragment = '<iframe src="https://example.com/video" onload="alert(1)"></iframe><p>text</p>'
    expect(formatter.strict(fragment)).to eq(HtmlAwareFormatter.new(fragment, false).to_s)
    expect(formatter.oembed(fragment)).to eq(Sanitize.fragment(fragment, Sanitize::Config::MASTODON_OEMBED))
    expect(formatter.strict(fragment)).to eq(HtmlAwareFormatter.new(fragment, false).to_s)
  end
end
