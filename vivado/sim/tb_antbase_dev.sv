`timescale 1ns / 1ps
module tb_antbase_dev;
    localparam integer WIDTH=13, HEIGHT=5, FRAME_WORDS=WIDTH*HEIGHT*51;
    reg clk=0;
    always #5 clk=~clk;
    reg rst_n=0;
    reg [31:0] control=32'h8000;
    wire [31:0] status, data;
    wire [3:0] keep;
    wire last, valid;
    reg ready=0;
    antbase_dev #(.WIDTH(WIDTH),.HEIGHT(HEIGHT)) dut (
        .clk(clk),.rst_n(rst_n),.control(control),.motor_period(32'd0),.motor_steps(16'd0),
        .status(status),.m_axis_tdata(data),.m_axis_tkeep(keep),.m_axis_tlast(last),
        .m_axis_tvalid(valid),.m_axis_tready(ready)
    );
    int count, completed;
    reg check_stability=0, random_ready=0, was_stalled=0;
    reg [31:0] rng=32'h8751d93a;
    reg [36:0] pending;
    always @(negedge clk) begin
        rng <= {rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
        ready <= random_ready && (rng[0] || rng[3]);
    end
    always @(posedge clk) begin
        if (!rst_n || control[1]) begin
            was_stalled=0;
            count=0;
            completed=0;
        end else begin
            if (check_stability && was_stalled && (!valid || {data,keep,last} !== pending))
                $fatal(1,"Output changed while stalled");
            was_stalled=valid && !ready;
            pending={data,keep,last};
            if (valid && ready) begin
                int pixel,x,y,group,word,d;
                reg [31:0] expected;
                reg valid_lane;
                pixel=count/51;
                x=pixel%WIDTH;
                y=pixel/WIDTH;
                group=(count/3)%17;
                word=count%3;
                expected=0;
                for (int lane=0;lane<8;lane++) begin
                    d=group*8+lane;
                    valid_lane=(x>0 && x<WIDTH-1 && y>0 && y<HEIGHT-1 && d<x);
                    if (word==0) expected[lane]=!valid_lane;
                    else if (valid_lane && (lane/4)==word-1)
                        expected[8*(lane%4)+:8]=8'((37-d)/2);
                end
                if (data!==expected || keep!==4'hf || last!==(count==FRAME_WORDS-1))
                    $fatal(1,"AXIS word=%0d got=%h want=%h last=%b",count,data,expected,last);
                if (last) begin
                    completed++;
                    count=0;
                end else count++;
            end
        end
    end
    task automatic trigger_frame;
        @(negedge clk); control[0]=1;
        @(negedge clk); control[0]=0;
    endtask
    initial begin
        repeat(4) @(negedge clk);
        rst_n=1;
        check_stability=1;
        trigger_frame();
        wait(valid);
        repeat(40) @(negedge clk);
        if (!status[0] || !valid) $fatal(1,"Expected BUSY and stalled valid");
        control[1]=1;
        repeat(4) @(negedge clk);
        if (valid || status[1:0]!==0) $fatal(1,"Reset failed under backpressure");
        control[1]=0;
        random_ready=1;
        trigger_frame();
        wait(completed==1);
        repeat(8) @(negedge clk);
        if (status[1:0]!==2'b10 || status[12]) $fatal(1,"First completion status %h",status);
        trigger_frame();
        wait(completed==2);
        repeat(8) @(negedge clk);
        if (valid || status[1:0]!==2'b10 || status[12]) $fatal(1,"Final completion status %h",status);
        $display("TB_ANTBASE_DEV_PASS words=%0d frames=%0d",FRAME_WORDS*completed,completed);
        $finish;
    end
    initial begin
        #2_000_000;
        $fatal(1,"Timeout word=%0d frames=%0d status=%h",count,completed,status);
    end
endmodule
