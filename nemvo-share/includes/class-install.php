<?php
/**
 * Activation, deactivation and database schema.
 *
 * @package NemvoShare
 */

namespace NemvoShare;

defined( 'ABSPATH' ) || exit;

/**
 * Install and upgrade routines.
 */
class Install {

	const DB_VERSION        = 2;
	const DB_VERSION_OPTION = 'nemvo_share_db_version';
	const ERROR_OPTION      = 'nemvo_share_db_error';
	const RETRY_TRANSIENT   = 'nemvo_share_db_retry';

	/**
	 * Activation: tables, encryption key, storage folder, share page, cron.
	 */
	public static function activate() {
		self::create_tables();
		Crypto::ensure_key();
		Storage::ensure();
		Frontend::ensure_page();
		Cron::schedule();
		Frontend::add_rewrite_rules();
		flush_rewrite_rules( false );
	}

	/**
	 * Deactivation: stop cron and remove the rewrite rules. Data stays.
	 *
	 * Flushing here would rebuild the rules with ours still in them (they were added on
	 * init in this request), so the stored rules are deleted instead and WordPress builds
	 * them again, without this plugin, on the next request.
	 */
	public static function deactivate() {
		Cron::unschedule();
		delete_option( 'rewrite_rules' );
	}

	/**
	 * Runs the schema update after a plugin update (activation hooks don't run then).
	 */
	public static function maybe_upgrade() {
		if ( (int) get_option( self::DB_VERSION_OPTION ) === self::DB_VERSION || get_transient( self::RETRY_TRANSIENT ) ) {
			return;
		}
		self::create_tables();
		Crypto::ensure_key();
		Storage::ensure();
		// Check the storage folder again: 1.0.3 no longer knows the old "outside" result.
		delete_option( Storage::PROBE_OPTION );
	}

	/**
	 * Why the tables could not be created, if they could not.
	 *
	 * @return string Empty when the tables are fine.
	 */
	public static function error() {
		return (string) get_option( self::ERROR_OPTION, '' );
	}

	/**
	 * Table names.
	 *
	 * @param string $name shares, files or log.
	 * @return string
	 */
	public static function table( $name ) {
		global $wpdb;
		return $wpdb->prefix . 'nemvo_share_' . $name;
	}

	/**
	 * Creates or updates the tables with dbDelta.
	 *
	 * The schema version is only recorded once every table and column is really there. When
	 * something is missing, the database's error is kept for the admin notice and Site Health,
	 * and the next try comes after a few minutes.
	 *
	 * @return bool Whether the tables are complete.
	 */
	public static function create_tables() {
		global $wpdb;
		require_once ABSPATH . 'wp-admin/includes/upgrade.php';

		$charset = $wpdb->get_charset_collate();
		$shares  = self::table( 'shares' );
		$files   = self::table( 'files' );
		$log     = self::table( 'log' );
		$errors  = array();

		// Up to 1.0.2 the stored file name was in a column called `stored`, a reserved word in
		// MySQL (MariaDB accepts it). Rename it where the table was created.
		if ( self::has_table( $files ) && self::has_column( $files, 'stored' ) && ! self::has_column( $files, 'stored_name' ) ) {
			$wpdb->query( $wpdb->prepare( "ALTER TABLE %i CHANGE %i %i varchar(80) NOT NULL DEFAULT ''", $files, 'stored', 'stored_name' ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery,WordPress.DB.DirectDatabaseQuery.SchemaChange -- renaming the plugin's own column on upgrade.
			$errors[] = $wpdb->last_error;
		}

		dbDelta(
			"CREATE TABLE {$shares} (
				id bigint(20) unsigned NOT NULL AUTO_INCREMENT,
				token_hash char(64) NOT NULL,
				token_enc text NOT NULL,
				title varchar(255) NOT NULL DEFAULT '',
				note_enc longtext NOT NULL,
				has_note tinyint(1) NOT NULL DEFAULT 0,
				password_hash varchar(255) NOT NULL DEFAULT '',
				password_enc text NOT NULL,
				expires_at datetime DEFAULT NULL,
				burn tinyint(1) NOT NULL DEFAULT 0,
				auto_delete tinyint(1) NOT NULL DEFAULT 1,
				notify tinyint(1) NOT NULL DEFAULT 0,
				status varchar(20) NOT NULL DEFAULT 'active',
				opened_at datetime DEFAULT NULL,
				claim_hash char(64) NOT NULL DEFAULT '',
				burn_deadline datetime DEFAULT NULL,
				ended_at datetime DEFAULT NULL,
				purged_at datetime DEFAULT NULL,
				views int(10) unsigned NOT NULL DEFAULT 0,
				downloads int(10) unsigned NOT NULL DEFAULT 0,
				last_access datetime DEFAULT NULL,
				created_by bigint(20) unsigned NOT NULL DEFAULT 0,
				created_at datetime NOT NULL,
				updated_at datetime NOT NULL,
				PRIMARY KEY  (id),
				UNIQUE KEY token_hash (token_hash),
				KEY status (status),
				KEY expires_at (expires_at)
			) {$charset};"
		);
		$errors[] = $wpdb->last_error;

		dbDelta(
			"CREATE TABLE {$files} (
				id bigint(20) unsigned NOT NULL AUTO_INCREMENT,
				share_id bigint(20) unsigned NOT NULL,
				name varchar(255) NOT NULL DEFAULT '',
				size bigint(20) unsigned NOT NULL DEFAULT 0,
				mime varchar(150) NOT NULL DEFAULT '',
				stored_name varchar(80) NOT NULL DEFAULT '',
				key_enc text NOT NULL,
				downloads int(10) unsigned NOT NULL DEFAULT 0,
				last_download datetime DEFAULT NULL,
				created_at datetime NOT NULL,
				PRIMARY KEY  (id),
				KEY share_id (share_id)
			) {$charset};"
		);
		$errors[] = $wpdb->last_error;

		dbDelta(
			"CREATE TABLE {$log} (
				id bigint(20) unsigned NOT NULL AUTO_INCREMENT,
				share_id bigint(20) unsigned NOT NULL,
				created_at datetime NOT NULL,
				event varchar(30) NOT NULL DEFAULT '',
				detail varchar(255) NOT NULL DEFAULT '',
				PRIMARY KEY  (id),
				KEY share_id (share_id)
			) {$charset};"
		);
		$errors[] = $wpdb->last_error;

		if ( self::has_table( $shares ) && self::has_table( $log ) && self::has_table( $files ) && self::has_column( $files, 'stored_name' ) ) {
			delete_option( self::ERROR_OPTION );
			delete_transient( self::RETRY_TRANSIENT );
			update_option( self::DB_VERSION_OPTION, self::DB_VERSION, true );
			return true;
		}
		$errors = array_filter( array_map( 'strval', $errors ) );
		update_option( self::ERROR_OPTION, $errors ? substr( implode( ' ', $errors ), 0, 1000 ) : __( 'The database did not say why.', 'nemvo-share' ), false );
		set_transient( self::RETRY_TRANSIENT, 1, 5 * MINUTE_IN_SECONDS );
		return false;
	}

	/**
	 * Does a table exist?
	 *
	 * @param string $table Full table name.
	 * @return bool
	 */
	private static function has_table( $table ) {
		global $wpdb;
		return $table === $wpdb->get_var( $wpdb->prepare( 'SHOW TABLES LIKE %s', $wpdb->esc_like( $table ) ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery
	}

	/**
	 * Does a table have a column?
	 *
	 * @param string $table  Full table name.
	 * @param string $column Column name.
	 * @return bool
	 */
	private static function has_column( $table, $column ) {
		global $wpdb;
		return null !== $wpdb->get_var( $wpdb->prepare( 'SHOW COLUMNS FROM %i LIKE %s', $table, $wpdb->esc_like( $column ) ) ); // phpcs:ignore WordPress.DB.DirectDatabaseQuery
	}
}
