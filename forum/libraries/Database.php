<?php
class Database {
	// One PDO handle per request, shared by every Database instance. Topic,
	// User and the db_helper functions each call `new Database`; sharing keeps
	// a request at one Postgres connection (the forum role has CONNECTION
	// LIMIT 2 on the shared sre-bible instance). Not persistent: Apache workers
	// must not pin idle connections.
	private static $sharedDbh = null;

	private $dbh;
	private $error;
	private $stmt;

	public function __construct() {
		if (self::$sharedDbh === null) {
			self::$sharedDbh = self::connect();
		}
		$this->dbh = self::$sharedDbh;
	}

	private static function connect() {
		$dsn = 'pgsql:host=' . DB_HOST . ';port=' . DB_PORT . ';dbname=' . DB_NAME;
		$options = array(
			PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
		);
		// Let the exception propagate so callers (and Apache's error log) get a
		// real cause. Log creds-free context first.
		try {
			return new PDO($dsn, DB_USER, DB_PASS, $options);
		} catch (PDOException $e) {
			error_log('[forum] DB connect failed dsn=' . $dsn . ' user=' . DB_USER . ' err=' . $e->getMessage());
			throw $e;
		}
	}


	public function query($query) {
		$this->stmt = $this->dbh->prepare($query);
	}


	public function bind($param, $value, $type = null) {
		if (is_null ( $type )) {
			switch (true) {
				case is_int ( $value ) :
					$type = PDO::PARAM_INT;
					break;
				case is_bool ( $value ) :
					$type = PDO::PARAM_BOOL;
					break;
				case is_null ( $value ) :
					$type = PDO::PARAM_NULL;
					break;
				default :
					$type = PDO::PARAM_STR;
			}
		}
		$this->stmt->bindValue ( $param, $value, $type );
	}


	public function execute(){
		return $this->stmt->execute();
	}


	public function resultset(){
		$this->execute();
		return $this->stmt->fetchAll(PDO::FETCH_OBJ);
	}


	public function single(){
		$this->execute();
		return $this->stmt->fetch(PDO::FETCH_OBJ);
	}

	/*
	 * First column of the first row (e.g. SELECT COUNT(*)).
	 */
	public function scalar(){
		$this->execute();
		return $this->stmt->fetchColumn();
	}


	public function rowCount(){
		return $this->stmt->rowCount();
	}


	public function beginTransaction(){
		return $this->dbh->beginTransaction();
	}


	public function endTransaction(){
		return $this->dbh->commit();
	}


	public function cancelTransaction(){
		return $this->dbh->rollBack();
	}
}
