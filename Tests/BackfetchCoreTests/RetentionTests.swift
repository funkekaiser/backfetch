import Testing

@testable import BackfetchCore

struct RetentionTests {
    /// Grouping by tags keeps an incomplete backup from replacing a complete one. One without a label must not
    /// be touched.
    @Test func touchesOnlyLabelledBackupsAndKeepsTheLabelsApart() {
        #expect(
            Retention.forgetArguments.joined(separator: " ") == """
                forget --tag backfetch,complete --tag backfetch,incomplete --group-by host,tags \
                --keep-hourly 168 --keep-daily 30 --keep-monthly unlimited
                """)
    }
}
