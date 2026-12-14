<?php
require('core/init.php');

//Create Topic Object
$topic = new Topic;

if(isset($_POST['do_create'])){
	if(!isLoggedIn()){
		redirect('index.php', 'Log in to post a topic', 'error');
	}
	//Create Validator Object
	$validate = new Validator;

	//Create Data Array
	$data = array();
	$data['title'] = $_POST['title'];
	$data['body'] = $_POST['body'];
	$data['category_id'] = requestId($_POST['category'] ?? null);
	$data['user_id'] = getUser()['user_id'];
	$data['last_activity'] = date("Y-m-d H:i:s");
	
	//Required Fields
	$field_array = array('title', 'body', 'category');
	
	// topics.title is varchar(100).
	if(strlen($data['title']) > 100){
		redirect('create.php', 'Titles are limited to 100 characters', 'error');
	}

	if($validate->isRequired($field_array) && $data['category_id'] !== null){
		//Register User
		if($topic->create($data)){
			redirect('index.php', 'Your topic has been posted', 'success');
		} else {
			redirect('create.php', 'Something went wrong with your post', 'error');
		}
	} else {
		redirect('create.php', 'Please fill in all required fields', 'error');
	}
}

//Get Template & Assign Vars
$template = new Template('templates/create.php');

//Assign Vars

//Display template
echo $template;